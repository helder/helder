package helder.tools.compiler;

import core.TType;
import hxmc.ir.Lower.nativeName;

using StringTools;

// The closed world's report (helder.engine.ui.World gathers its facts) from
// hxmc's own reach of the lowered program, natively: the features linked,
// the functions marked @:world.links that stay live, and a warning at each
// call of an opener (@:world.opens) in live code of the program's own files
// (an opener's own calls are its own). The walk of the typed code for those
// calls covers the live functions only; their reach is hxmc's (Reach.run:
// Driver.run's, after, keeps the same functions).
class World {
	public final linked:Array<String> = [];
	// whether an opener is live: the cascade and every tag linked
	public var opens(default, null) = false;
	public final warnings:Array<{text:String, pos:core.Globals.Pos}> = [];

	// (helder's directories, as the program's own classes of it are found: helder/ in each root)
	final roots:Array<String> = [];
	final files = new Map<String, Bool>();
	final warned = new Map<String, Bool>();

	function new() {}

	// whether the program uses the engine's documents: a class marked by
	// helder.engine.ui.World.watch, as its macros meet markup or a CSS module
	public static function watched(com:context.Common.CommonContext):Bool {
		for (t in com.types) switch t {
			case TClassDecl(c) if (core.Meta.has(Custom(":world.watch"), c.clMeta)): return true;
			case _:
		}
		return false;
	}

	// what the program links, its warnings given to the compiler
	public static function of(com:context.Common.CommonContext, p:hxmc.ir.Ir.Program):World {
		hxmc.ir.Reach.run(p, false);
		final live = [for (f in p.funcs) f.name => true];
		final w = new World();
		for (t in com.types) switch t {
			case TClassDecl(c) if (c.clModule.mPath.pack[0] == "helder"):
				final m = c.clModule.mPath, tail = m.pack.slice(1).concat([m.name + ".hx"]).join("/");
				if (!c.clPos.pfile.endsWith(tail)) continue;
				final file = haxe.io.Path.normalize(sys.FileSystem.fullPath(c.clPos.pfile));
				if (file.endsWith("/helder/" + tail)) {
					final r = file.substr(0, file.length - tail.length);
					if (!w.roots.contains(r)) w.roots.push(r);
				}
			case _:
		}
		for (t in com.types) switch t {
			case TClassDecl(c): w.visit(c, live);
			case _:
		}
		w.linked.sort(Reflect.compare);
		for (x in w.warnings) com.warning(WUser, com.warningOptions, x.text, x.pos);
		return w;
	}

	function visit(c:TClass, live:Map<String, Bool>) {
		final prefix = nativeName(c) + "_";
		if (live.exists(prefix + "_init")) {
			if (c.clInit != null && c.clInit.cfExpr != null) walk(c.clInit.cfExpr);
			for (f in c.clStatics) if (f.cfExpr != null && f.cfKind.match(Var(_))) walk(f.cfExpr);
		}
		for (f in c.clStatics) field(f, live.exists(prefix + f.cfName));
		for (f in c.clFields) field(f, live.exists(prefix + f.cfName));
		if (c.clConstructor != null) field(c.clConstructor, live.exists(prefix + "new"));
	}

	function field(f:TClassField, live:Bool) {
		if (!live) return;
		for (m in f.cfMeta) if (core.Meta.metaEq(Custom(":world.links"), m.meta)) for (e in m.exprs) switch e.expr {
			case EConst(String(s, _)) if (!linked.contains(s)): linked.push(s);
			case _:
		}
		if (opener(f)) {
			opens = true;
			return;
		}
		if (f.cfExpr != null && !f.cfKind.match(Var(_))) walk(f.cfExpr);
	}

	static inline function opener(f:TClassField):Bool
		return core.Meta.has(Custom(":world.opens"), f.cfMeta);

	function walk(e:TExpr) {
		switch e.eexpr {
			case TCall({eexpr: TField(_, FStatic(_, f))}, args) if (args.length == 1 && opener(f)):
				switch args[0].eexpr {
					case TConst(TString(why)):
						warn('$why: the whole DOM and cascade linked', e.epos);
						return;
					case _:
				}
			case TField(_, FStatic(_, f) | FInstance(_, _, f)) if (opener(f)):
				final m = core.Meta.get(Custom(":world.opens"), f.cfMeta);
				final why = m.exprs.length == 0 ? "this" : switch m.exprs[0].expr {
					case EConst(String(s, _)): s;
					case _: "this";
				}
				warn('$why links the whole DOM and cascade', e.epos);
			case _:
		}
		core.Texpr.iter(walk, e);
	}

	function warn(text:String, pos:core.Globals.Pos) {
		if (!own(pos.pfile)) return;
		// (a place called from several live functions: once)
		final key = pos.pfile + ":" + pos.pmin + "-" + pos.pmax + text;
		if (warned.exists(key)) return;
		warned.set(key, true);
		warnings.push({text: text, pos: pos});
	}

	// (a place in the program's own files: not helder's, not a library's or
	// the standard library's, nor a macro's; warnings only there)
	function own(file:String):Bool {
		final known = files.get(file);
		if (known != null) return known;
		var ok = file != "" && file.charAt(0) != "?";
		if (ok) {
			final path = haxe.io.Path.normalize(sys.FileSystem.fullPath(file));
			ok = !Lambda.exists(roots, r -> path.startsWith(r)) && path.indexOf("/node_modules/") < 0 && path.indexOf("/std/") < 0;
		}
		files.set(file, ok);
		return ok;
	}
}
