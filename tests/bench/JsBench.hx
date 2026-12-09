import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.jit.Jit;

// Standalone native JS benchmark runner for tests/bench/js.mjs.
// Pre-compiled once via hxmc; runs a self-contained JS benchmark script through
// helder.js.eval.Eval with performance.now() backed by haxe.Timer.stamp().
//
// Usage: bin/bench/JsBench <script.js> [--stats]
class JsBench {
	static function main() {
		Builtins.freezeBuiltins = false;
		if (Sys.getEnv("JIT") == "0") Jit.enabled = false;

		Seed.libInit();
		Seed.libInstallAll();
		Eval.install();
		Modules.install();
		Promises.report = _ -> {};

		var t0 = haxe.Timer.stamp();
		var g:JsObject = Builtins.globals.get("globalThis");
		var perf = new JsObject(Builtins.ObjectProto);
		perf.setOwn("now", Builtins.nativeFunction("now", 0, (_, _, _) -> (haxe.Timer.stamp() - t0) * 1000.0), Attr.HIDDEN);
		g.setOwn("performance", perf, Attr.HIDDEN);
		g.setOwn("__print", Builtins.nativeFunction("__print", 1, (_, a, _) -> {
			Sys.println(Seed.text(Lib.arg(a, 0)));
			return Lib.undef();
		}), Attr.HIDDEN);

		var args = Sys.args();
		var scriptPath:Null<String> = null;
		var showStats = false;
		for (a in args) {
			if (a == "--stats") showStats = true;
			else if (scriptPath == null) scriptPath = a;
		}
		if (scriptPath == null) {
			Sys.stderr().writeString("Usage: JsBench <script.js> [--stats]\n");
			Sys.exit(1);
		}
		var src = sys.io.File.getContent(scriptPath);
		try {
			Eval.script(src, scriptPath);
		} catch (e:Dynamic) {
			var msg = try Seed.consoleText(e) catch (_:Dynamic) Std.string(e);
			Sys.stderr().writeString("JsBench error: " + msg + "\n");
			Sys.exit(1);
		}
		if (showStats) {
			Sys.println("__JIT_STATS__ " + haxe.Json.stringify({
				compiled: Jit.compiledCount,
				slotsCompiled: helder.js.eval.jit.SlotsJit.compiledCount,
				mirEnabled: helder.js.eval.jit.MirJit.enabled,
				mirCompiled: helder.js.eval.jit.MirJit.compiledCount,
				mirInlined: helder.js.eval.jit.MirJit.inlinedCount,
				mirRuns: helder.js.eval.jit.MirJit.runCount,
				mirBails: helder.js.eval.jit.MirJit.bailoutCount,
				mirRejects: helder.js.eval.jit.MirJit.rejectLog,
				osrCompiled: Jit.osrCompiledCount,
				osrEntries: Jit.osrEntryCount,
				bailouts: Jit.bailoutCount,
				osrBailouts: Jit.osrBailoutCount
			}));
		}
	}
}
