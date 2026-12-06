package helder.js;

// The built-ins' members a compiled program installs: those whose names
// it spells (-D helder.names, the TypeScript frontend's: Features.names),
// and those the runtime itself looks up by name (KEPT). Without the define
// (an interpreter's program, one whose names come when it runs, a Haxe
// program's scripts) every one. A member's install written
// `Named.only("map", fixed(p, "map", ...))` is left out, and what only it
// calls, where the program spells none of its names.
@:hxmc.memo
class Named {
	// (the protocols' names: what the runtime and the lowering call by name)
	static final KEPT = ["toString", "valueOf", "toJSON", "toISOString", "toLocaleString", "constructor", "prototype", "length", "name", "message", "stack",
		"cause", "then", "next", "return", "throw", "done", "value", "values", "keys", "entries", "join", "push", "slice", "charCodeAt", "exec", "flags",
		"lastIndex", "source", "get", "set", "has", "add", "resolve", "apply", "call", "bind"];

	// (names: a member's name, or an array of the names one install makes)
	public static macro function only(names:haxe.macro.Expr, install:haxe.macro.Expr):haxe.macro.Expr
		return spelled(names) ? install : macro {};

	// (one value where the program spells one of names, else another)
	public static macro function either(names:haxe.macro.Expr, yes:haxe.macro.Expr, no:haxe.macro.Expr):haxe.macro.Expr
		return spelled(names) ? yes : no;

	#if macro
	static function spelled(names:haxe.macro.Expr):Bool {
		if (haxe.macro.Context.defined("helder.eval")) return true;
		var given = haxe.macro.Context.definedValue("helder.names");
		if (given == null) return true;
		var spelled = given.split(",");
		var list = switch names.expr {
			case EArrayDecl(xs): xs;
			case _: [names];
		}
		return Lambda.exists(list, n -> switch n.expr {
			case EConst(CString(s, _)): KEPT.contains(s) || spelled.contains(s);
			case _: haxe.macro.Context.error("Named: a member's name, as a string", n.pos);
		});
	}
	#end
}
