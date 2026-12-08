package helder.tools.tsc.api;

#if macro
import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;

using StringTools;

// A Haxe module's TypeScript module (its `.hx` file: what a root's index.ts
// re-exports, `export * from './helder/app/os/App.hx'`, or what a program
// imports of its own) made from its code, not written by hand: its
// declaration class (helder.lib.hx.<module>, what Modules reads and
// Manifest builds) is defined when it is first looked up. A module with
// the marker declares what is marked:
//
//   @:typescript class Page ...            a class: its public members, or those marked
//   @:typescript(opaque) class Svg ...     a class whose values only pass through
//   @:typescript abstract Color ...        an abstract, a typedef or an enum: a type
//   @:typescript function signal(...)      a module-level function, by its name
//   @:typescript(functions) class Render   its marked statics as functions (macros: no module-level one)
//   ... @:typescript function run(...)     a member marked: its class too, those members only
//   @:typescript.jsx(base) ...             on a class or abstract: the module declares JSX's namespace too
//   @:typescript.renderers(Class, ...)     on a class: renderers its markup reaches its types do not name
//   @:typescript.markup                    on a class: the default ones (MARKUP: lowercase TSX is HTML)
//
// one without it (a program's own, a package a root's index.ts re-exports
// whole) declares what is public: its types, its module-level functions.
// Its declarations are written into helder's cache (Generator.dir) for
// helder's modules, what a build lays over their files for tsgo and the
// content mapper answers; a program's own, made when it is imported.
class Libraries {
	// the renderers markup reaches when its types name none (@:typescript.markup): the DOM's
	static final MARKUP:Array<Expr> = [macro helder.engine.ui.HtmlRenderer];

	// (a Haxe module's declaration class: helder.lib.hx.<its path>)
	public static inline var HX = "helder.lib.hx";

	static var installed = false;
	// (a program's own Haxe modules its TypeScript imports: a name looked
	// up under helder.lib.hx, Array from within it, is no module of these;
	// helder's own, helder.*, always are)
	static final imported:Array<String> = [];

	public static function allow(modules:Array<String>) {
		for (m in modules) if (!imported.contains(m)) imported.push(m);
		install();
	}

	public static function install() {
		if (installed) return;
		installed = true;
		Context.onTypeNotFound(name -> {
			if (!name.startsWith(HX + ".")) return null;
			var module = name.substr(HX.length + 1);
			return module.startsWith("helder.") || imported.contains(module) ? define(module) : null;
		});
	}

	// (a module has the marker, @:typescript or one of its own, on a type or a
	// member: what is marked is declared, else what is public. Its metadata,
	// not its text: a file read outside the typing of a module keeps hxmc's
	// module cache from writing the build)
	static function hasMarker(types:Array<Type>):Bool {
		function has(meta:MetaAccess):Bool {
			for (m in meta.get()) if (m.name == ":typescript" || m.name.startsWith(":typescript.")) return true;
			return false;
		}
		function any(fields:Array<ClassField>):Bool
			return Lambda.exists(fields, f -> has(f.meta));
		for (t in types) switch t {
			case TInst(_.get() => c, _): if (has(c.meta) || any(c.fields.get()) || any(c.statics.get())) return true;
			case TAbstract(_.get() => a, _):
				if (has(a.meta)) return true;
				if (a.impl != null && any(a.impl.get().statics.get())) return true;
			case TType(_.get() => d, _): if (has(d.meta)) return true;
			case TEnum(_.get() => e, _):
				if (has(e.meta)) return true;
				for (c in e.constructs) if (has(c.meta)) return true;
			case _:
		}
		return false;
	}

	// A Haxe module's declaration class
	static function define(module:String):Null<TypeDefinition> {
		var types = try Context.getModule(module) catch (_:Dynamic) null;
		if (types == null || types.length == 0) return null;
		var file:Null<String> = null;
		for (t in types) switch t {
			case TInst(c, _): file ??= Context.getPosInfos(c.get().pos).file;
			case TAbstract(a, _): file ??= Context.getPosInfos(a.get().pos).file;
			case TType(d, _): file ??= Context.getPosInfos(d.get().pos).file;
			case TEnum(e, _): file ??= Context.getPosInfos(e.get().pos).file;
			case _:
		}
		var marked = hasMarker(types);
		var classes:Array<Expr> = [], types_:Array<Expr> = [], functions:Array<Expr> = [], jsx:Array<Expr> = [], renderers:Array<Expr> = [];
		for (t in types)
			switch t {
				case TInst(_.get() => c, _) if (c.kind.match(KModuleFields(_))):
					for (f in c.statics.get()) if (marked ? f.meta.has(":typescript") : f.isPublic)
						functions.push(macro $i{f.name} = $p{(Modules.typePath(c) + "." + f.name).split(".")});
				case TInst(_.get() => c, _) if (!c.isPrivate && c.kind.match(KNormal) && marked && marker(c.meta) == "functions"):
					for (f in c.statics.get()) if (f.meta.has(":typescript"))
						functions.push(macro $i{f.name} = $p{(Modules.typePath(c) + "." + f.name).split(".")});
				case TInst(_.get() => c, _) if (!c.isPrivate && c.kind.match(KNormal) && !(c.isInterface && !marked)):
					for (m in c.meta.extract(":typescript.jsx")) for (e in m.params ?? []) jsx.push(e);
					for (m in c.meta.extract(":typescript.renderers")) for (e in m.params ?? []) renderers.push(e);
					if (c.meta.has(":typescript.markup")) for (e in MARKUP) renderers.push(e);
					if (!marked) classes.push(path(Modules.typePath(c)));
					else if (marker(c.meta) == "opaque") types_.push(path(Modules.typePath(c)));
					else if (c.meta.has(":typescript") || Lambda.exists(c.fields.get().concat(c.statics.get()), f -> f.meta.has(":typescript")))
						classes.push(path(Modules.typePath(c)));
				case TAbstract(_.get() => a, _) if (!a.isPrivate && (!marked || a.meta.has(":typescript"))):
					for (m in a.meta.extract(":typescript.jsx")) for (e in m.params ?? []) jsx.push(e);
					types_.push(path(qualified(a.module, a.pack, a.name)));
				case TType(_.get() => d, _) if (!d.isPrivate && (!marked || d.meta.has(":typescript"))):
					types_.push(path(qualified(d.module, d.pack, d.name)));
				case TEnum(_.get() => e, _) if (!e.isPrivate && (!marked || e.meta.has(":typescript"))):
					types_.push(path(qualified(e.module, e.pack, e.name)));
				case _:
			}
		var meta:Metadata = [{name: ":typescript", params: [macro $v{file ?? module.split(".").join("/")}], pos: Context.currentPos()}];
		function add(n:String, es:Array<Expr>)
			if (es.length > 0) meta.push({name: n, params: es, pos: Context.currentPos()});
		add(":typescript.classes", classes);
		add(":typescript.types", types_);
		add(":typescript.functions", functions);
		add(":typescript.jsx", jsx);
		add(":typescript.renderers", renderers);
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

	static function qualified(module:String, pack:Array<String>, name:String):String
		return module.split(".").pop() == name ? pack.concat([name]).join(".") : module + "." + name;

	static function path(p:String):Expr
		return macro $p{p.split(".")};
}
#end
