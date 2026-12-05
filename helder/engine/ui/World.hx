package helder.engine.ui;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;

// The closed world's build layer: what a program can do to its documents,
// as the compiler learns it, and what that links. Producers (HtmlRenderer's
// and HtmlTags' macros, CssModule, the TypeScript frontend's markup; later
// compiled JS scanned, other compilers' CSS, a Vite plugin) give facts, each
// with its source position (fact); the engine marks what decides the link:
// a function that links a feature (@:world.links("table layout")) and one
// that opens the world, linking the cascade and every tag
// (@:world.opens("innerHTML of a run-time string")). Once the program is
// lowered, helder's compiler reports from hxmc's reach of it
// (helder.tools.compiler.World): the features linked ("helder: linked:
// table layout, markers"), and a warning at each place in live code that
// calls an opener (an opener's own calls are its own). Facts keep their
// positions for a verbose report later.
class World {
	// a producer's fact: a stylesheet, a tag, a class or class set, a literal
	// style, a constant HTML string, an opener (kind), its value, where
	public static function fact(kind:String, value:String, pos:Position) {
		facts.push({kind: kind, value: value, pos: pos});
		clear();
	}

	public static final facts:Array<{kind:String, value:String, pos:Position}> = [];

	// the mark of a class whose program gets the report (watch's, CssModule's)
	public static inline var MARK = ":world.watch";

	// (the report asked for, on the class being built: helder's compiler makes
	// it from hxmc's reach, helder.tools.compiler.World)
	public static function watch() {
		clear();
		Context.getLocalClass()?.get().meta.add(MARK, [], Context.currentPos());
	}

	static var clearing = false;

	// (the facts forgotten once a compilation is done)
	static function clear() {
		if (clearing) return;
		clearing = true;
		Context.onGenerate(_ -> {
			clearing = false;
			facts.resize(0);
		}, false);
	}
}
#end
