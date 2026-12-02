package helder.tools.tsc;

// What a TypeScript program links of the engine's features: the functions
// marked @:world.links that hxmc's reach keeps of the program as lowered.
// helder.engine.ui.World makes the same line for a Haxe program from its
// typed code; a TypeScript program's typed code is the runtime's seed, whose
// main keeps every part the lowering may call, so it is read here, once the
// program is lowered. The reach is hxmc's own (Reach.run: it prunes the
// program, and Driver.run's, after, keeps the same functions).
class Linked {
	public static function of(com:context.Common.CommonContext, p:hxmc.ir.Ir.Program):Array<String> {
		hxmc.ir.Reach.run(p, false);
		final live = [for (f in p.funcs) f.name => true];
		final out:Array<String> = [];
		for (t in com.types)
			switch t {
				case TClassDecl(c):
					final prefix = hxmc.ir.Lower.nativeName(c) + "_";
					for (f in c.clStatics.toArray().concat(c.clFields.toArray()))
						for (m in f.cfMeta)
							if (core.Meta.metaEq(Custom(":world.links"), m.meta) && live.exists(prefix + f.cfName))
								for (e in m.exprs)
									switch e.expr {
										case EConst(core.Ast.Constant.String(s, _)) if (!out.contains(s)): out.push(s);
										case _:
									}
				case _:
			}
		out.sort(Reflect.compare);
		return out;
	}

	// whether an opener (@:world.opens) is kept, after of()'s reach: the
	// cascade and every tag linked
	public static function opens(com:context.Common.CommonContext, p:hxmc.ir.Ir.Program):Bool {
		final live = [for (f in p.funcs) f.name => true];
		for (t in com.types)
			switch t {
				case TClassDecl(c):
					final prefix = hxmc.ir.Lower.nativeName(c) + "_";
					for (f in c.clStatics.toArray().concat(c.clFields.toArray()))
						if (core.Meta.has(Custom(":world.opens"), f.cfMeta) && live.exists(prefix + f.cfName)) return true;
				case _:
			}
		return false;
	}
}
