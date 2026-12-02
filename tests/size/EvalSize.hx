import helder.js.Seed;
import helder.js.eval.Eval;

// The size lane's eval program: the runtime's built-ins, all installed as a
// program that names eval has them, and the interpreter (helder.js.eval),
// whose own code the lane holds under its budget (programs.json).
// EvalSize <source>...: each one's value
class EvalSize {
	static function main() {
		Seed.libInit();
		Seed.libInstallAll();
		Seed.libInstallEval();
		for (source in Sys.args()) Sys.println(Seed.consoleText(Eval.run(source)));
	}
}
