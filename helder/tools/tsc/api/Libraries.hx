package helder.tools.tsc.api;

#if macro
import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import helder.tools.compiler.Roots;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// A library's TypeScript module (`helder/<name>`) made from its root's code,
// not written by hand: its declaration class (helder.lib.<Name>, what
// Modules reads and Manifest builds) is defined when it is first looked up,
// from what is marked @:typescript in the root (helder.tools.compiler.Roots: the
// one whose library.json names it):
//
//   @:typescript class Page ...            a class: its public members, or those marked
//   @:typescript(opaque) class Svg ...     a class whose values only pass through
//   @:typescript abstract Color ...        an abstract, a typedef or an enum: a type
//   @:typescript function signal(...)      a module-level function, by its name
//   @:typescript(functions) class Render   its marked statics as functions (macros: no module-level one)
//   ... @:typescript function run(...)     a member marked: its class too, those members only
//
// and its library.json's "typescript" ({jsx, renderers, references,
// internal, packages}: what the module adds that is no type's). Only the
// modules whose text has the marker are typed. Its declarations are written
// into helder's cache (Generator.dir), what a build and the content mapper
// answer for the root's index.helder.
class Libraries {
	public static inline var PACK = "helder.lib";
	// (a Haxe module a TypeScript program imports: helder.lib.hx.<its path>)
	public static inline var HX = "helder.lib.hx";

	static var installed = false;
	// (the Haxe modules this build's TypeScript imports: a name looked up
	// under helder.lib.hx, Array from within it, is no module of these)
	static final imported:Array<String> = [];

	public static function allow(modules:Array<String>) {
		for (m in modules) if (!imported.contains(m)) imported.push(m);
		install();
	}

	public static function install() {
		if (installed) return;
		installed = true;
		Context.onTypeNotFound(name -> {
			if (name.startsWith(HX + ".")) return imported.contains(name.substr(HX.length + 1)) ? user(name.substr(HX.length + 1)) : null;
			if (!name.startsWith(PACK + ".")) return null;
			var cls = name.substr(PACK.length + 1);
			return define(cls.charAt(0).toLowerCase() + cls.substr(1));
		});
	}

	// the declaration class of each library helder has a module of (Generator's)
	public static function all(src:String):Array<String>
		return [for (r in Roots.libraries(src)) {
			var m = manifest(r);
			if (m != null && m.typescript != false) PACK + "." + className(m.name);
		}];

	public static function className(name:String):String
		return [for (p in name.split("/")) p.charAt(0).toUpperCase() + p.substr(1)].join("");

	static function manifest(root:String):Null<Dynamic>
		return try haxe.Json.parse(File.getContent('$root/library.json')) catch (_:Dynamic) null;

	// whether this build's class path has the library's root
	public static function has(decl:String):Bool {
		var cls = decl.substr(PACK.length + 1);
		return root(cls.charAt(0).toLowerCase() + cls.substr(1)) != null;
	}

	// (the library's folder: helder/<name> under one of the class paths)
	static function root(name:String):Null<String> {
		for (cp in Context.getClassPath()) {
			var d = Path.join([cp == "" ? "." : cp, "helder", name]);
			if (manifest(d)?.name == name) return d;
		}
		return null;
	}

	static function define(name:String):Null<TypeDefinition> {
		var root = root(name);
		if (root == null) return null;
		var m:Dynamic = manifest(root), ts:Dynamic = m.typescript ?? {};
		var classes:Array<Expr> = [], types:Array<Expr> = [], functions:Array<Expr> = [];
		for (module in marked(root))
			for (t in (try Context.getModule(module) catch (_:Dynamic) []))
				switch t {
					case TInst(_.get() => c, _) if (c.kind.match(KModuleFields(_))):
						for (f in c.statics.get()) if (f.meta.has(":typescript"))
							functions.push(macro $i{f.name} = $p{(Modules.typePath(c) + "." + f.name).split(".")});
					case TInst(_.get() => c, _) if (!c.isPrivate && c.kind.match(KNormal) && marker(c.meta) == "functions"):
						for (f in c.statics.get()) if (f.meta.has(":typescript"))
							functions.push(macro $i{f.name} = $p{(Modules.typePath(c) + "." + f.name).split(".")});
					case TInst(_.get() => c, _) if (!c.isPrivate && c.kind.match(KNormal)):
						if (marker(c.meta) == "opaque") types.push(path(Modules.typePath(c)));
						else if (c.meta.has(":typescript") || Lambda.exists(c.fields.get().concat(c.statics.get()), f -> f.meta.has(":typescript")))
							classes.push(path(Modules.typePath(c)));
					case TAbstract(_.get() => a, _) if (!a.isPrivate && a.meta.has(":typescript")):
						types.push(path(qualified(a.module, a.pack, a.name)));
					case TType(_.get() => d, _) if (!d.isPrivate && d.meta.has(":typescript")):
						types.push(path(qualified(d.module, d.pack, d.name)));
					case TEnum(_.get() => e, _) if (!e.isPrivate && e.meta.has(":typescript")):
						types.push(path(qualified(e.module, e.pack, e.name)));
					case _:
				}
		var meta:Metadata = [{name: ":typescript", params: [macro $v{"helder/" + name}], pos: Context.currentPos()}];
		function add(n:String, es:Array<Expr>)
			if (es.length > 0) meta.push({name: n, params: es, pos: Context.currentPos()});
		add(":typescript.classes", classes);
		add(":typescript.types", types);
		add(":typescript.functions", functions);
		add(":typescript.packages", [for (p in strings(ts.packages)) path(p)]);
		add(":typescript.internal", [for (p in strings(ts.internal)) macro $i{p}]);
		add(":typescript.references", [for (p in strings(ts.references)) macro $v{p}]);
		add(":typescript.jsx", [for (p in strings(ts.jsx)) macro $i{p}]);
		add(":typescript.renderers", [for (p in strings(ts.renderers)) path(p)]);
		meta.push({name: ":build", params: [macro helder.tools.tsc.api.Manifest.build()], pos: Context.currentPos()});
		// (placed at the root's library.json: the module's root)
		var at = Context.makePosition({file: Path.join([FileSystem.fullPath(root), "library.json"]), min: 0, max: 0});
		return {pack: PACK.split("."), name: className(name), pos: at, meta: meta, kind: TDClass(), fields: []};
	}

	// A Haxe module's declaration class: what the module has public (its
	// types; a module-level function, a class's public statics as its
	// members), its TypeScript module named by its path
	static function user(module:String):Null<TypeDefinition> {
		var types = try Context.getModule(module) catch (_:Dynamic) null;
		if (types == null) return null;
		var classes:Array<Expr> = [], aliases:Array<Expr> = [], functions:Array<Expr> = [];
		var file:Null<String> = null;
		for (t in types)
			switch t {
				case TInst(_.get() => c, _) if (c.kind.match(KModuleFields(_))):
					file ??= Context.getPosInfos(c.pos).file;
					for (f in c.statics.get()) if (f.isPublic)
						functions.push(macro $i{f.name} = $p{(Modules.typePath(c) + "." + f.name).split(".")});
				case TInst(_.get() => c, _) if (!c.isPrivate && c.kind.match(KNormal) && !c.isInterface):
					file ??= Context.getPosInfos(c.pos).file;
					classes.push(path(Modules.typePath(c)));
				case TAbstract(_.get() => a, _) if (!a.isPrivate):
					aliases.push(path(qualified(a.module, a.pack, a.name)));
				case TType(_.get() => d, _) if (!d.isPrivate):
					aliases.push(path(qualified(d.module, d.pack, d.name)));
				case TEnum(_.get() => e, _) if (!e.isPrivate):
					aliases.push(path(qualified(e.module, e.pack, e.name)));
				case _:
			}
		var meta:Metadata = [{name: ":typescript", params: [macro $v{module.split(".").join("/")}], pos: Context.currentPos()}];
		function add(n:String, es:Array<Expr>)
			if (es.length > 0) meta.push({name: n, params: es, pos: Context.currentPos()});
		add(":typescript.classes", classes);
		add(":typescript.types", aliases);
		add(":typescript.functions", functions);
		meta.push({name: ":build", params: [macro helder.tools.tsc.api.Manifest.build()], pos: Context.currentPos()});
		var parts = (HX + "." + module).split(".");
		var name = parts.pop();
		var at = Context.makePosition({file: file ?? Context.getPosInfos(Context.currentPos()).file, min: 0, max: 0});
		return {pack: parts, name: name, pos: at, meta: meta, kind: TDClass(), fields: []};
	}

	// (@:typescript(opaque), @:typescript(functions): its argument)
	static function marker(meta:MetaAccess):Null<String> {
		for (m in meta.extract(":typescript")) if (m.params != null && m.params.length > 0) return haxe.macro.ExprTools.toString(m.params[0]);
		return null;
	}

	static function strings(v:Dynamic):Array<String>
		return v == null ? [] : [for (x in (v : Array<Dynamic>)) Std.string(x)];

	static function qualified(module:String, pack:Array<String>, name:String):String
		return module.split(".").pop() == name ? pack.concat([name]).join(".") : module + "." + name;

	static function path(p:String):Expr
		return macro $p{p.split(".")};

	// the root's modules whose text has the marker, sorted (their order the declarations')
	static function marked(root:String):Array<String> {
		var out = [];
		function walk(dir:String, pack:String)
			for (n in (try FileSystem.readDirectory(dir) catch (_:Dynamic) [])) {
				var p = '$dir/$n';
				if (FileSystem.isDirectory(p)) walk(p, '$pack.$n')
				else if (n.endsWith(".hx") && !n.endsWith(".test.hx") && ~/^[ \t]*@:typescript\b/m.match(File.getContent(p)))
					out.push('$pack.${n.substr(0, n.length - 3)}');
			}
		// (its package: its folder's path from helder/ on: helder.app, helder.platform.apple)
		var parts = Path.normalize(FileSystem.fullPath(root)).split("/");
		walk(root, parts.slice(parts.lastIndexOf("helder")).join("."));
		out.sort(Reflect.compare);
		return out;
	}
}
#end
