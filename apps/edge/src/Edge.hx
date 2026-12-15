import helder.js.Bridge;
import helder.js.Builtins;
import helder.js.Lib;
import helder.js.PromiseRt;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.Vm;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.jit.SsaIr;

using StringTools;

// helder-edge: fast, lightweight WinterCG JavaScript runtime powered by Helder's VM + Tier-1/Tier-2 JIT.
class Edge {
	static final VERSION = "0.1.0";
	static final USAGE = "helder-edge " + VERSION + " — WinterCG JavaScript runtime (Helder VM + JIT)

usage: helder-edge [options] <script.js | module.mjs> [args...]
       helder-edge -e <expression>

Options:
  -e, --eval <code...>  evaluate JavaScript source directly
  --module / --script   force ES module or classic script mode (default: auto-detect)
  --max-tier=N          0 interpreter, 1 Tier-1 baseline JIT, 2 Tier-2 SSA JIT (default)
  --jitless / --no-jit  run interpreter only (--max-tier=0)
  --trace-deopt         log bailouts out of compiled code
  --dump-ssa[=NAME]     dump Tier-2 SSA IR for functions matching NAME
  --print-opt-code[=N]  dump compiled machine code hex for functions matching N
  -v, --version         print version
  -h, --help            show this help
";

	static function fail(message:String, code = 2):Void {
		Sys.stderr().writeString(message + "\n");
		Sys.exit(code);
	}

	static function main() {
		var args = Sys.args();
		var file:Null<String> = null;
		var evalSrc:Null<String> = null;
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
				case "-v" | "--version":
					Sys.println("helder-edge " + VERSION);
					Sys.exit(0);
				case "-e" | "--eval":
					if (value != null) evalSrc = value
					else if (i < args.length) evalSrc = args[i++]
					else fail("helder-edge: --eval requires code");
					break;
				case "--max-tier" | "--max-opt":
					var n = Std.parseInt(value ?? "");
					if (n == null || n < 0) fail("--max-tier: 0, 1 or 2");
					maxTier = n > 2 ? 2 : n;
				case "--jitless" | "--no-jit":
					maxTier = 0;
				case "--trace-deopt":
					SsaBuilder.traceDeopt = true;
				case "--dump-ssa":
					SsaBuilder.dumpSsa = true;
					SsaBuilder.ssaFilter = value ?? "*";
				case "--print-opt-code":
					SsaBuilder.printCode = true;
					SsaBuilder.codeFilter = value ?? "*";
				case "--module":
					kind = "module";
				case "--script":
					kind = "script";
				case _:
					fail("helder-edge: unknown option " + a + "\n" + USAGE);
			}
		}
		if (file == null && evalSrc == null) fail(USAGE);
		if (Sys.getEnv("JIT") == "0") maxTier = 0;

		// (as node has them: the built-ins writable, a polyfill may patch them)
		Builtins.freezeBuiltins = false;
		// (performance.now as node's: a script here is the user's own, not a page's)
		helder.js.WebGlobals.clockSteps = 0;
		WinterGlobals.install();
		Bridge.boot(null, maxTier >= 1);
		if (maxTier < 2) SsaBuilder.enabled = false;
		Bridge.syncDomGlobals(null);

		var path = "";
		var src = "";
		if (evalSrc != null) {
			path = "<eval>";
			src = evalSrc;
			if (kind == "") kind = Sniff.isModule(src) ? "module" : "script";
		} else {
			path = sys.FileSystem.absolutePath(file);
			if (!sys.FileSystem.exists(path) || sys.FileSystem.isDirectory(path)) fail("helder-edge: cannot read " + file, 1);
			src = sys.io.File.getContent(path);
			if (src.startsWith("#!")) src = "//" + src.substr(2);
			if (kind == "") kind = path.endsWith(".mjs") ? "module" : path.endsWith(".cjs") ? "script" : Sniff.isModule(src) ? "module" : "script";
		}
		var code = 0;
		try {
			if (kind == "module") runModule(path, src) else runScript(path, src);
			if (PromiseRt.loop != null) PromiseRt.loop.drainStandaloneTimers();
			Promises.runEventLoop();
		} catch (e:Dynamic) {
			uncaught(e);
			code = 1;
		}
		Sys.stdout().flush();
		Sys.exit(code);
	}

	static function runScript(path:String, src:String) {
		Eval.script(src, path);
	}

	static function runModule(path:String, src:String) {
		var url = "file://" + path;
		Modules.fetch = u -> {
			var p = u.startsWith("file://") ? StringTools.urlDecode(u.substr(7)) : u;
			return sys.FileSystem.exists(p) && !sys.FileSystem.isDirectory(p) ? sys.io.File.getContent(p) : null;
		};
		var m = Modules.compile(url, src, false);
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
