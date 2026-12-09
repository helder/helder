import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.jit.Jit;
import helder.js.eval.jit.JitTrace;
import helder.js.eval.jit.MirJit;
import helder.js.eval.jit.SlotsJit;

using StringTools;

// helder-js: a script or a module run on helder's JS engine (helder.js.eval:
// the interpreter, SlotsJit and MirJit), with the web's minimum common API
// as its globals (WinterCG) and none of node's. Diagnostics go to stderr or
// --trace-out, never to stdout, so a script's output compares with node's.
class Js {
	static final USAGE = "usage: helder-js [options] <script.js | module.mjs> [args...]

Tiers (as node's --max-opt and --jitless):
  --max-tier=N          0 the interpreter alone, 1 up to SlotsJit (baseline), 2 up to MirJit (default)
  --jitless             --max-tier=0
  --no-slots-jit        no SlotsJit (nor MirJit, which SlotsJit enters)
  --no-mir-jit          no MirJit
  --no-osr              no on-stack replacement into compiled loops
  --mir-sync            MirJit compiles on the main thread (as HELDER_MIR_ASYNC=0)
  --mir-budget=N        bytecode words a loop function runs in SlotsJit before MirJit compiles it

Diagnostics (JSON lines on stderr, or --trace-out):
  --trace-tier          each function's tier changes: counts, bytecode size, compile time by phase
  --trace-deopt         each bailout out of compiled code: function, pc, op, reason
  --print-code=NAME     the bytecode, MIR before and after Opt and the machine code of functions named NAME (* any)
  --print-ic=NAME       the inline caches' feedback of functions named NAME (* any), when the script ends
  --jit-stats           a summary when the script ends (one JSON line)
  --trace-out=FILE      write the diagnostics to FILE
  --module / --script   run the file as a module or a classic script (default: .mjs a module, else a script
                        unless it has a top-level import or export)
";

	static function fail(message:String, code = 2):Void {
		Sys.stderr().writeString(message + "\n");
		Sys.exit(code);
	}

	static function main() {
		var args = Sys.args();
		var file:Null<String> = null;
		var kind = "";
		var maxTier = 2;
		var i = 0;
		while (i < args.length) {
			var a = args[i++];
			if (file != null) break;
			if (!a.startsWith("-") || a == "-") {
				file = a;
				break;
			}
			var eq = a.indexOf("="), name = eq < 0 ? a : a.substr(0, eq), value = eq < 0 ? null : a.substr(eq + 1);
			switch name {
				case "-h" | "--help":
					Sys.print(USAGE);
					Sys.exit(0);
				case "--max-tier" | "--max-opt":
					var n = Std.parseInt(value ?? "");
					if (n == null || n < 0) fail("--max-tier: 0, 1 or 2");
					maxTier = n > 2 ? 2 : n;
				case "--jitless":
					maxTier = 0;
				case "--no-slots-jit":
					SlotsJit.enabled = false;
				case "--no-mir-jit":
					MirJit.enabled = false;
				case "--no-osr":
					Jit.osrThreshold = 1 << 30;
				case "--mir-sync":
					MirJit.async = false;
				case "--mir-budget":
					var n = Std.parseInt(value ?? "");
					if (n == null || n < 1) fail("--mir-budget: bytecode words a loop function runs before MirJit");
					SlotsJit.mirLoopBudget = n;
				case "--trace-tier":
					JitTrace.tier = true;
				case "--trace-deopt":
					JitTrace.deopt = true;
				case "--print-code":
					JitTrace.printCode = value ?? "*";
				case "--print-ic":
					JitTrace.printIc = value ?? "*";
				case "--jit-stats":
					JitTrace.stats = true;
				case "--trace-out":
					if (value == null) fail("--trace-out=FILE");
					JitTrace.open(value);
				case "--module":
					kind = "module";
				case "--script":
					kind = "script";
				case _:
					fail("helder-js: unknown option " + a + "\n" + USAGE);
			}
		}
		if (file == null) fail(USAGE);
		if (Sys.getEnv("JIT") == "0") maxTier = 0;
		if (maxTier < 2) MirJit.enabled = false;
		if (maxTier < 1) Jit.enabled = false;
		JitTrace.start();

		// (as node has them: the built-ins writable, a polyfill may patch them)
		Builtins.freezeBuiltins = false;
		// (performance.now as node's: a script here is the user's own, not a page's)
		helder.js.WebGlobals.clockSteps = 0;
		WinterGlobals.install();

		var path = sys.FileSystem.absolutePath(file);
		if (!sys.FileSystem.exists(path) || sys.FileSystem.isDirectory(path)) fail("helder-js: cannot read " + file, 1);
		var src = sys.io.File.getContent(path);
		if (src.startsWith("#!")) src = "//" + src.substr(2);
		if (kind == "") kind = path.endsWith(".mjs") ? "module" : path.endsWith(".cjs") ? "script" : Sniff.isModule(src) ? "module" : "script";
		var code = 0;
		try {
			if (kind == "module") runModule(path, src) else runScript(path, src);
			Promises.runEventLoop();
		} catch (e:Dynamic) {
			uncaught(e);
			code = 1;
		}
		JitTrace.finish();
		Sys.stdout().flush();
		Sys.exit(code);
	}

	static function runScript(path:String, src:String) {
		var fn = Eval.compile(src, helder.js.eval.Parser.SCRIPT, path);
		JitTrace.root(fn.code.code);
		helder.js.eval.Run.call(fn, fn.code, helder.js.eval.Run.currentGlobal(), [], Lib.undef());
	}

	static function runModule(path:String, src:String) {
		var url = "file://" + path;
		Modules.fetch = u -> {
			var p = u.startsWith("file://") ? StringTools.urlDecode(u.substr(7)) : u;
			return sys.FileSystem.exists(p) && !sys.FileSystem.isDirectory(p) ? sys.io.File.getContent(p) : null;
		};
		var m = Modules.compile(url, src, false);
		JitTrace.root(m.code);
		Modules.requests(m);
		Modules.link(m);
		var rejected:Dynamic = null, failed = false;
		var p = Modules.evaluate(m);
		if (p != null) Lib.callNamed(p, "then", [Builtins.nativeFunction("", 1, (_, _, _) -> Lib.undef()), Builtins.nativeFunction("", 1, (_, a, _) -> {
			failed = true;
			rejected = Lib.arg(a, 0);
			return Lib.undef();
		})]);
		Promises.runEventLoop();
		if (failed) throw rejected;
	}

	static function uncaught(e:Dynamic) {
		var text = try Builtins.uncaughtText(e) catch (_:Dynamic) try Seed.text(e) catch (_:Dynamic) "an error";
		Sys.stdout().flush();
		Sys.stderr().writeString("Uncaught " + text + "\n");
	}
}
