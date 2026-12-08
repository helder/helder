package helder.tools.tsc.api;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
#end

// A TypeScript program's literal style attributes (<div style="gap: 4px">)
// made each renderer's where they are written, as Haxe's markup has them
// (Renders' styleOf: helder.engine.ui's compiled when the program is
// built, no cascade linked): the frontend lists them before typing; once
// typed, each renderer with a styleOf gets a class of their values,
// helder.js.TsStyles_<renderer>, a function each (name), which the
// lowering calls; its __init__ names them for hxmc to lower, dropped after.
class Styles {
	// (each function's name: the same for the same text, the lowering's too)
	public static function name(text:String):String
		return "s_" + haxe.crypto.Md5.encode(text).substr(0, 12);

	#if macro
	static final literals:Array<Literal> = [];
	static final done = new Map<String, Bool>();
	static var hooked = false;

	public static function define(list:Array<Literal>) {
		for (l in list) if (!Lambda.exists(literals, x -> x.text == l.text)) literals.push(l);
		if (hooked) return;
		hooked = true;
		Context.onAfterTyping(types -> {
			for (t in types) switch t {
				case TClassDecl(r) if (renders(r.get())):
					var c = r.get(), path = c.pack.concat([c.name]);
					var id = path.join("_");
					if (done.exists(id)) continue;
					done.set(id, true);
					var fields:Array<Field> = [], keep:Array<Expr> = [];
					for (l in literals) {
						var pos = Context.makePosition({file: l.file, min: l.min, max: l.max});
						var value = {expr: EConst(CString(l.text, DoubleQuotes)), pos: pos}, n = name(l.text);
						fields.push({
							name: n,
							access: [APublic, AStatic],
							kind: FFun({args: [], ret: macro :Dynamic, expr: macro @:pos(pos) return $p{path}.styleOf($value)}),
							pos: pos
						});
						keep.push(macro keep.push($i{n}));
					}
					var cls = macro class Keep {
						static function __init__()
							if (helder.js.Interop.keeping()) {
								var keep:Array<Dynamic> = [];
								$b{keep};
							}
					};
					cls.name = "TsStyles_" + id;
					cls.pack = ["helder", "js"];
					cls.fields = cls.fields.concat(fields);
					cls.meta = [{name: ":keep", pos: Context.currentPos()}];
					Context.defineType(cls);
				case _:
			}
		});
	}

	// (a renderer whose styles are made where markup writes them: Renders' styleOf)
	static function renders(c:ClassType):Bool
		return Lambda.exists(c.interfaces, i -> i.t.toString() == "helder.view.Renders")
			&& Lambda.exists(c.statics.get(), f -> f.name == "styleOf" && f.kind.match(FMethod(MethMacro)));
	#end
}

typedef Literal = {
	final text:String;
	final file:String;
	final min:Int;
	final max:Int;
}
