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
