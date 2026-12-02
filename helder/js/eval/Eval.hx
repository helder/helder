package helder.js.eval;

import helder.js.Values;

// eval and Function for a program that names them: source compiled to
// bytecode when the program runs (Parser, Resolve) and run by Run, over the
// runtime's own values and built-ins. Installed by Eval.install;
// a program that does not install it links none of this. (Seed.libInstallEval,
// for compiled TypeScript, exists where the frontend defines helder.eval.)
class Eval {
	static var installed = false;

	public static function install() {
		if (installed) return;
		installed = true;
		Builtins.init();
		var eval = Builtins.nativeFunction("eval", 1, (_, a, _) -> {
			var x = Lib.arg(a, 0);
			return Std.isOfType(x, String) ? run(x) : x;
		});
		Builtins.globals.set("eval", eval);
		var g:JsObject = Builtins.globals.get("globalThis");
		g.setOwn("eval", eval, Attr.HIDDEN);
		var f:JsFunction = Builtins.globals.get("Function");
		f.native = (_, a, _) -> {
			var n = a.length;
			var params = [for (i in 0...n - 1) Seed.text(a[i])].join(",");
			var body = n > 0 ? Seed.text(a[n - 1]) : "";
			// (how libraries find the global object, lodash's: a sloppy function's this, which strict code has not)
			if (n == 1 && StringTools.trim(body) == "return this") return Builtins.nativeFunction("anonymous", 0, (_, _, _) -> Builtins.globals.get("globalThis"));
			// (the body alone first: it may not close the function and go on)
			compile("(function anonymous(\n) {\n" + body + "\n})");
			return run("(function anonymous(" + params + "\n) {\n" + body + "\n})");
		};
	}

	// source to a function of no arguments that runs it (a SyntaxError where it does not parse)
	public static function compile(src:String):JsFunction {
		var fd = Parser.program(src);
		return Run.make(Resolve.create(fd, src), []);
	}

	// a program's value, run in the global scope (strict: its declarations are its own)
	public static function run(src:String):Dynamic {
		var fn = compile(src);
		return Run.call(fn, fn.code, Builtins.globals.get("globalThis"), [], Lib.undef());
	}
}
