/*
 * ES modules: loaded, linked and evaluated, after QuickJS's js_resolve_module,
 * js_link_module (js_inner_module_linking, js_resolve_export,
 * js_create_module_function) and js_evaluate_module (quickjs.c). A
 * module's imports, declarations and import.meta are its function's closure
 * variables (Parser.moduleClosure): its cells, shared with the modules that
 * import them, so a binding is live.
 *
 * QuickJS Javascript Engine
 *
 * Copyright (c) 2017-2025 Fabrice Bellard
 * Copyright (c) 2017-2025 Charlie Gordon
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
package helder.js.eval;

import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Run;

class Module {
	public var url:String;
	public var def:ModuleDef;
	public var code:Code;
	public var requested:Array<Module> = [];
	public var refs:Array<Ref> = null;
	public var closure:Closure = null;
	// (0 new, 1 linked, 2 evaluating, 3 evaluated)
	public var status = 0;
	public var namespace:JsObject = null;
	// (its evaluation's promise where it or a dependency awaits at its top level, else null)
	public var promise:Dynamic = null;
	public var error:Dynamic = null;
	public var failed = false;
	public function new(url:String) this.url = url;
}

class Modules {
	// a module's source by its URL (null: none); a page's loader sets it
	public static var fetch:String->Null<String> = null;
	static var registry = new Map<String, Module>();

	// (a fresh module map: a test's, a new page's)
	public static function reset() {
		registry = new Map();
		imports = new Map();
		scopes = [];
	}

	// Evaluate module operations with a worker's own registry and loader.
	public static function withRegistry<T>(reg:Map<String, Module>, loader:Null<String->Null<String>>, f:() -> T):T {
		var prevReg = registry, prevFetch = fetch;
		registry = reg;
		if (loader != null) fetch = loader;
		try {
			var r = f();
			registry = prevReg;
			fetch = prevFetch;
			return r;
		} catch (e:Dynamic) {
			registry = prevReg;
			fetch = prevFetch;
			throw e;
		}
	}

	public static function install() {
		Eval.install();
		Run.dynamicImport = (spec, referrer) -> {
			try {
				var m = load(resolve(Seed.text(spec), referrer));
				link(m);
				var p = evaluate(m);
				var ns = namespace(m);
				if (p == null) return promise("resolve", ns);
				return Lib.callNamed(p, "then", [Builtins.nativeFunction("", 1, (_, _, _) -> ns)]);
			} catch (e:Dynamic) return promise("reject", e);
		};
	}

	static function promise(how:String, v:Dynamic):Dynamic return Lib.callNamed(Builtins.global("Promise"), how, [v]);

	// a page's import map (<script type="importmap">): specifiers to URLs,
	// by the whole specifier or a prefix ending in "/", scopes by the
	// referrer's URL first
	static var imports:Map<String, String> = new Map();
	static var scopes:Array<{prefix:String, imports:Map<String, String>}> = [];

	// (the map's JSON, its URLs resolved against the page's)
	public static function importMap(json:String, base:String) {
		var m:Dynamic = haxe.Json.parse(json);
		function table(o:Dynamic):Map<String, String> {
			var t = new Map<String, String>();
			if (o != null) for (k in Reflect.fields(o)) {
				var v = Reflect.field(o, k);
				if (Std.isOfType(v, String)) t.set(k, url(v, base));
			}
			return t;
		}
		for (k => v in table(m.imports)) imports.set(k, v);
		if (m.scopes != null) for (k in Reflect.fields(m.scopes)) scopes.push({prefix: url(k, base), imports: table(Reflect.field(m.scopes, k))});
		scopes.sort((a, b) -> b.prefix.length - a.prefix.length);
	}

	// (an address in the page: a bare name is relative to it, unlike a specifier)
	static function url(s:String, base:String):String
		return resolve(s.indexOf("://") > 0 || StringTools.startsWith(s, "/") || StringTools.startsWith(s, "./") || StringTools.startsWith(s, "../") ? s : "./" + s, base, false);

	// a specifier's entry in a table: the whole of it, else its longest prefix ending in "/"
	static function lookup(t:Map<String, String>, spec:String):Null<String> {
		var exact = t.get(spec);
		if (exact != null) return exact;
		var best:String = null;
		for (k in t.keys()) if (StringTools.endsWith(k, "/") && StringTools.startsWith(spec, k) && (best == null || k.length > best.length)) best = k;
		return best == null ? null : t.get(best) + spec.substr(best.length);
	}

	static function mapped(spec:String, referrer:Null<String>):Null<String> {
		if (referrer != null) for (s in scopes) if (StringTools.startsWith(referrer, s.prefix)) {
			var r = lookup(s.imports, spec);
			if (r != null) return r;
		}
		return lookup(imports, spec);
	}

	// a specifier against the module or page it is in: the import map's, else relative ("./", "../", "/") or a URL
	public static function resolve(spec:String, referrer:Null<String>, map = true):String {
		if (map) {
			var m = mapped(spec, referrer);
			if (m != null) return m;
		}
		if (spec.indexOf("://") > 0 || StringTools.startsWith(spec, "data:")) return spec;
		if (!StringTools.startsWith(spec, "./") && !StringTools.startsWith(spec, "../") && !StringTools.startsWith(spec, "/"))
			return Lib.error("TypeError", "Failed to resolve module specifier \"" + spec + "\"");
		var base = referrer == null ? "" : referrer;
		var hash = base.indexOf("#");
		if (hash >= 0) base = base.substr(0, hash);
		var scheme = "", at = base.indexOf("://");
		if (at > 0) {
			var path = base.indexOf("/", at + 3);
			scheme = path < 0 ? base : base.substr(0, path);
			base = path < 0 ? "/" : base.substr(path);
		}
		var parts = StringTools.startsWith(spec, "/") ? [] : base.split("/");
		if (!StringTools.startsWith(spec, "/")) parts.pop();
		for (p in spec.split("/")) switch p {
			case ".":
			case "..": if (parts.length > 1 || parts.length == 1 && parts[0] != "") parts.pop();
			case _: parts.push(p);
		}
		var out = parts.join("/");
		if (StringTools.startsWith(spec, "/") && !StringTools.startsWith(out, "/")) out = "/" + out;
		return scheme + out;
	}

	// a module and those it requests, each parsed once by its URL
	public static function load(url:String):Module {
		var m = registry.get(url);
		if (m != null) return m;
		var src = fetch == null ? null : fetch(url);
		if (src == null) return Lib.error("TypeError", "Failed to fetch module " + url);
		return compile(url, src);
	}

	// a module from source (an inline module script's: its URL the page's),
	// with what it requests unless `deep` is false (requests() loads them)
	public static function compile(url:String, src:String, deep = true):Module {
		var m = new Module(url);
		registry.set(url, m);
		try {
			var fd = Parser.program(src, Parser.MODULE);
			fd.url = url;
			m.def = fd.module;
			m.code = Resolve.create(fd, src);
		} catch (e:Dynamic) {
			registry.remove(url);
			// (which module: its URL with the error's line)
			if (Lib.isObject(e)) Lib.putNamed(e, "message", Seed.text(Lib.get(e, "message")) + " in " + url);
			throw e;
		}
		if (deep) requests(m);
		return m;
	}

	public static function requests(m:Module) {
		if (m.requested.length == 0) for (spec in m.def.requests) m.requested.push(load(resolve(spec, m.url)));
	}

	// ---- linking

	static function cells(m:Module, seen:Array<Module>) {
		if (seen.indexOf(m) >= 0) return;
		seen.push(m);
		if (m.refs == null) {
			// the imports' cells come from their modules; its declarations' are its own
			var cvs = m.code.closureVars, n = m.def.imports.length;
			m.refs = [for (i in 0...cvs.length) i < n ? null : new Ref(cvs[i].isLexical ? Run.UNINIT : Lib.undef())];
			var meta = new JsObject(null);
			meta.setOwn("url", m.url);
			m.refs[cvs.length - 1].v = meta;
			m.closure = new Closure(m.code, m.refs);
		}
		for (r in m.requested) cells(r, seen);
	}

	// the cell an export names, through re-exports (ResolveExport); null where none, ambiguous a star's conflict
	static var ambiguous = new Ref(null);
	static function resolveExport(m:Module, name:String, seen:Array<String>):Ref {
		var key = m.url + "\x00" + name;
		if (seen.indexOf(key) >= 0) return null;
		seen.push(key);
		for (e in m.def.exports) if (e.name == name) return local(m, e.local);
		for (e in m.def.indirect) if (e.name == name) {
			var from = m.requested[e.request];
			if (e.imported == "*") return new Ref(namespace(from));
			return resolveExport(from, e.imported, seen);
		}
		if (name == "default") return null;
		var found:Ref = null;
		for (s in m.def.stars) {
			var r = resolveExport(m.requested[s], name, seen);
			if (r == ambiguous) return r;
			if (r != null) {
				if (found != null && found != r) return ambiguous;
				found = r;
			}
		}
		return found;
	}

	// (a module's own binding's cell, an import's included)
	static function local(m:Module, name:String):Ref {
		var cvs = m.code.closureVars;
		for (i in 0...cvs.length) if (cvs[i].name == name) {
			if (m.refs[i] == null) importCell(m, i);
			return m.refs[i];
		}
		return null;
	}

	static function importCell(m:Module, i:Int) {
		var imp = m.def.imports[i], from = m.requested[imp.request];
		if (imp.name == "*") {
			m.refs[i] = new Ref(namespace(from));
			return;
		}
		m.refs[i] = ambiguous;
		var r = resolveExport(from, imp.name, []);
		if (r == null || r == ambiguous) Lib.error("SyntaxError", (r == null ? "The requested module '" : "The requested module '") + from.url + "' does "
			+ (r == null ? "not provide an export named '" : "provide an ambiguous export named '") + imp.name + "'");
		m.refs[i] = r;
	}

	public static function link(m:Module) {
		if (m.status > 0) return;
		var graph = [];
		cells(m, graph);
		for (g in graph) if (g.status == 0) for (i in 0...g.def.imports.length) if (g.refs[i] == null || g.refs[i] == ambiguous) importCell(g, i);
		// (an indirect export must resolve, used or not)
		for (g in graph) if (g.status == 0) for (e in g.def.indirect) if (e.imported != "*") {
			var r = resolveExport(g.requested[e.request], e.imported, []);
			if (r == null || r == ambiguous) Lib.error("SyntaxError", "The requested module '" + g.requested[e.request].url + "' does not provide an export named '" + e.imported + "'");
		}
		// (its function declarations made before any module runs: cycles see them)
		for (g in graph) if (g.status == 0) {
			var cvs = g.code.closureVars, n = g.def.imports.length;
			var fd = g.code.consts;
			for (i in n...cvs.length - 1) {
				var pool:Null<Int> = g.code.functions.get(cvs[i].name);
				if (pool != null) g.refs[i].v = Run.moduleFunction(fd[pool], g.closure);
			}
			g.status = 1;
		}
	}

	// ---- the namespace

	public static function namespace(m:Module):JsObject {
		if (m.namespace != null) return m.namespace;
		var ns = new JsObject(null);
		m.namespace = ns;
		var names = exportNames(m, []);
		names.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		for (name in names) {
			var r = resolveExport(m, name, []);
			if (r == null || r == ambiguous) continue;
			var cell = r;
			// (a live binding: read each time; Lib's accessors are not the spec's data properties, a limit)
			ns.setOwn(name, new Accessor(Builtins.nativeFunction(name, 0, (_, _, _) -> {
				if (cell.v == Run.UNINIT) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
				return cell.v;
			}), null), Attr.LOCKED);
		}
		ns.setOwn(Symbols.toStringTag, "Module", Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		ns.extensible = false;
		return ns;
	}

	static function exportNames(m:Module, seen:Array<Module>):Array<String> {
		if (seen.indexOf(m) >= 0) return [];
		seen.push(m);
		var out = [for (e in m.def.exports) e.name].concat([for (e in m.def.indirect) e.name]);
		for (s in m.def.stars) for (n in exportNames(m.requested[s], seen)) if (n != "default" && out.indexOf(n) < 0) out.push(n);
		return out;
	}

	// ---- evaluation

	// a module's body after its dependencies' (depth first, each once): null
	// where all of it ran now, else the promise of its end (top-level await)
	public static function evaluate(m:Module):Dynamic {
		if (m.failed) throw m.error;
		if (m.status >= 2) return m.promise;
		m.status = 2;
		var pending = [];
		try {
			for (r in m.requested) {
				var p = evaluate(r);
				if (p != null) pending.push(p);
			}
		} catch (e:Dynamic) {
			m.failed = true;
			m.error = e;
			throw e;
		}
		function body():Dynamic {
			var fn = Run.make(m.code, m.refs);
			var r = Run.call(fn, fn.code, Lib.undef(), [], Lib.undef());
			return m.code.funcKind == FuncKind.NORMAL ? null : r;
		}
		if (pending.length == 0) {
			try m.promise = body() catch (e:Dynamic) {
				m.failed = true;
				m.error = e;
				m.status = 3;
				throw e;
			}
		} else {
			var all = Lib.callNamed(Builtins.global("Promise"), "all", [Lib.array(pending)]);
			m.promise = Lib.callNamed(all, "then", [Builtins.nativeFunction("", 1, (_, _, _) -> body())]);
		}
		m.status = 3;
		return m.promise;
	}
}
