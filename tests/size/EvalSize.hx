import helder.js.Seed;
import helder.js.eval.Eval;
import helder.js.eval.Modules;

// The size lane's eval program: the runtime's built-ins, all installed as a
// program that names eval has them, and the interpreter (helder.js.eval)
// with modules, whose own code the lane holds under its budget (programs.json).
// EvalSize <source>...: each one's value; EvalSize --module <file>: a module graph from files
class EvalSize {
	static function main() {
		Seed.libInit();
		Seed.libInstallAll();
		Eval.install();
		Modules.install();
		var args = Sys.args();
		// (--parse <file>... --module/--script: each one compiled, not run)
		if (args.length > 1 && args[0] == "--parse") {
			var kind = args.indexOf("--script") >= 0 ? helder.js.eval.Parser.SCRIPT : helder.js.eval.Parser.MODULE;
			for (file in args.slice(1)) if (!StringTools.startsWith(file, "--")) {
				var src = sys.io.File.getContent(file);
				var t = haxe.Timer.stamp();
				var r = try {
					helder.js.eval.Resolve.create(helder.js.eval.Parser.program(src, kind), src);
					"ok";
				} catch (e:Dynamic) Seed.consoleText(e);
				Sys.println(file + ": " + r + " (" + Math.round((haxe.Timer.stamp() - t) * 1000) + " ms)");
			}
			return;
		}
		if (args.length == 2 && args[0] == "--module") {
			Modules.fetch = url -> sys.FileSystem.exists(url) ? sys.io.File.getContent(url) : null;
			try {
				var m = Modules.load(sys.FileSystem.fullPath(args[1]));
				Modules.link(m);
				Modules.evaluate(m);
				helder.js.Promises.runEventLoop();
			} catch (e:Dynamic) Sys.println("threw " + Seed.consoleText(e));
			return;
		}
		for (source in args) Sys.println(Seed.consoleText(Eval.run(source)));
	}
}
