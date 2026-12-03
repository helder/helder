package lanes;

import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import lanes.Tools.*;

using StringTools;

class Cli {
	public static final LANES:Array<Lane> = [
		{name: "unit", about: "the *.test.hx files natively, the slow ones left out: the local default (bun run test)", run: unit},
		{name: "test", about: "every *.test.hx and *.test.ts, natively and as wasm32-wasi, the slow ones too (CI's)", run: helderTest},
		{name: "fuzz", about: "the robustness properties soaked (FUZZ_SECONDS each, FUZZ_SEED), then helder's TypeScript against node (FUZZ_TS_SECONDS)", run: fuzz},
		{name: "cli", about: "helder build, run, dev and devices", run: cli},
		{name: "devtools", about: "the devtools protocol without a window", run: devtools},
		{name: "devtools-clients", about: "Puppeteer, Playwright and chrome-devtools-mcp driving the helder browser (a window; npm installs the clients)", run: devtoolsClients},
		{name: "declarations", about: "the generated TypeScript declarations", run: declarations},
		{name: "typescript", about: "helder.js's programs against tsc and node", run: () -> run(NODE, ["tests/typescript/run.mjs"].concat(shardArgs()).concat(workerCount == null ? [] : ["--jobs", Std.string(workerCount)]))},
		{name: "test262", about: "tc39's test262 through helder's frontend as JavaScript, natively (tests/test262: a pinned checkout, manifest.json the gate; args: parts of paths; --interp: through helder.js.eval, test/language too, manifest-interp.json the gate)", run: () -> run(NODE, ["tests/test262/run.mjs"].concat(Css.laneArgs))},
		{name: "typescript-native", about: "helder/js's definitions where their systems are", run: () -> run(NODE, ["tests/typescript/native.mjs"])},
		{name: "dev", about: "helder.core.dev.Hot and signals across a reload", run: dev},
		{name: "dev-host", about: "helder dev's host swapping shared libraries", run: devHost},
		{name: "compiler-web", about: "helder's toolchain as wasm in a worker", run: compilerWeb},
		{name: "libraries", about: "each library's index.ts re-exports its marked modules; the libraries each one uses, and their cycles (tests/libraries.mjs)", run: () -> run(NODE, ["tests/libraries.mjs"])}
	];

	// (the properties with a limit, each run FUZZ_SECONDS (20) natively from
	// FUZZ_SEED (random: a failure says its seed); a case that hangs,
	// crashes or blows up is left in bin/fuzz/properties)
	static final FUZZ = ["tests/image/Fuzz.test.hx", "tests/pdf/Fuzz.test.hx", "tests/media/Fuzz.test.hx", "tests/text/Fuzz.test.hx",
		"helder/engine/css/Css.test.hx", "helder/core/graph/AtomsModel.test.hx", "helder/engine/dom/Dom.test.hx",
		"helder/engine/dom/XmlParser.test.hx", "helder/core/compress/Brotli.test.hx", "helder/engine/text/Woff.test.hx", "helder/engine/text/Colr.test.hx"];

	static function fuzz() {
		// (its own bin/fuzz: beside the test lane under -j, the two wrote one bin/test/src)
		run(helderCli(), ["test"].concat(FUZZ).concat(["--target", "host", "--out", "bin/fuzz"]),
			["HELDER_PROPERTY_SOAK" => Sys.getEnv("FUZZ_SECONDS") ?? "20", "HELDER_PROPERTY_SEED" => Sys.getEnv("FUZZ_SEED") ?? "random", "HELDER_SLOW" => "1"]);
		// (helder's TypeScript against node: FUZZ_TS_SECONDS (300) of random
		// programs, its findings shrunk and kept with the properties'. One
		// server: two grew to 7 and 9 GB in their cold builds and the CI
		// runner's 16 GB ran out, the runner stopped (run 46958955663))
		run(NODE, ["tests/typescript/fuzz/fuzz.mjs", "--seconds", Sys.getEnv("FUZZ_TS_SECONDS") ?? "300", "--jobs", "1", "--out", "bin/fuzz/typescript",
			"--store", "bin/fuzz/properties"], ["HELDER_PROPERTY_SEED" => Sys.getEnv("FUZZ_SEED") ?? "random"]);
	}

	static function helderTest() {
		run(helderCli(), ["test", "--target", "all"], ["HELDER_SLOW" => "1"]);
	}

	// (a local run: no wasm build, no TypeScript build, no test that takes seconds)
	static function unit() {
		run(helderCli(), ["test", "--target", "host", "--haxe"]);
	}

	// (the project: tests/cli/project copied, helder in its node_modules as a
	// package.json naming this checkout's src/: no link, which rmrf would follow)
	static function cli() {
		var h = helderCli();
		Sys.println('helder: ${Math.round(FileSystem.stat(h).size / 1024)} KB');
		// (the grammar, its parser's own tests helder/tools/cli/Options.test.hx:
		// helder alone is help; the positional never a target; one error format)
		var none = new Map();
		expect(h, [], none, "helder <entry>                 shorthand for: helder dev <entry>");
		expect(h, ["build", "--help"], none, "  -o, --out <path>   build's output");
		expect(h, ["help", "dev"], none, "  --port <n>");
		expect(h, ["web"], none, "helder: `web` is a target: use helder dev --target web", 2);
		expect(h, ["build", "web", "tests/cli/counter"], none, "helder build: one entry, not web and tests/cli/counter", 2);
		expect(h, ["build", "web"], none, "helder build: `web` is a target: use --target web", 2);
		expect(h, ["run", "--bogus"], none, "helder run: unknown option --bogus (helder run --help)", 2);
		expect(h, ["dev", "--target"], none, "helder dev: --target takes a value", 2);
		expect(h, ["build", "-d", "emulator-5554"], none, "helder build: -d/--device picks a phone, emulator or simulator", 2);
		expect(h, ["run", "tests/cli/counter", "--target", "ios-arm64"], none, "helder run: --target ios-arm64: an iPhone needs a signing identity (not yet)", 2);
		// (helder test's filters: paths absolute or not pick files, the rest names; filters that pick no test fail)
		var at = FileSystem.fullPath("helder/app/os");
		expect(h, ["test", '$at/Pointers.test.hx', '$at/Seal.test.hx', "--target", "host"], none, "across 2 files");
		expect(h, ["test", "helder/app/os/Pointers.test.hx", "no test is called this", "--target", "host"], none, "helder test: no test on host matches", 1);
		expect(h, ["test", '$at/Pointers.test.hx', "helder/app/ui", "--target", "host"], none, "no test file under helder/app/ui");
		// (helder devices: no adb on the PATH, an empty directory; then a stand-in adb)
		rmrf("bin/cli/path");
		mkdirs("bin/cli/path/none");
		final noAdb = ["PATH" => FileSystem.fullPath("bin/cli/path/none"), "ADB" => "", "ANDROID_HOME" => "", "ANDROID_SDK_ROOT" => ""];
		expect(h, ["devices"], noAdb, "adb not found");
		expect(h, ["run", "tests/cli/counter", "--target", "android"], noAdb, "adb not found (Android's platform-tools on the PATH, or ADB)", 1);
		expect(h, ["devices"], noAdb, 'host  this machine');
		if (!HOST.startsWith("windows-")) {
			mkdirs("bin/cli/path/adb");
			File.saveContent("bin/cli/path/adb/adb", "#!/bin/sh\necho 'List of devices attached'\necho 'emulator-5554  device product:sdk_gphone64 model:Pixel_7 device:emu64xa transport_id:1'\n");
			run("chmod", ["+x", "bin/cli/path/adb/adb"]);
			expect(h, ["devices"], ["PATH" => FileSystem.fullPath("bin/cli/path/adb"), "ADB" => ""], "emulator-5554  Pixel 7");
			// (helder's compiler that does not build: a stand-in node for
			// build.mjs, more errors than a pipe holds, exit code 1: the
			// errors and the build's exit code 1, not a wait for ever nor
			// hxmc's compiler in its place; on Linux timeout's 124 if it
			// waits, macOS having no timeout)
			mkdirs("bin/cli/path/node");
			File.saveContent("bin/cli/path/node/node", "#!/bin/sh\ni=0\nwhile [ $i -lt 1000 ]; do\n  echo \"helder/tools/compiler/Compiler.hx:1: characters 1-2 : a stand-in error, line $i of a compiler that does not build\" >&2\n  i=$((i + 1))\ndone\nexit 1\n");
			run("chmod", ["+x", "bin/cli/path/node/node"]);
			final broken = ["HELDER_NODE" => FileSystem.fullPath("bin/cli/path/node/node"), "HELDER_BUILD_SERVER" => "0"];
			final linux = HOST.startsWith("linux-");
			final counter = (linux ? ["120", h] : []).concat(["build", "tests/cli/counter/Counter.hx", "-o", "bin/cli/broken-compiler"]);
			// (~105 KB of errors, more than a pipe holds: the last of them, then the failure)
			expect(linux ? "timeout" : h, counter, broken, "line 999 of a compiler that does not build\n    error helder's compiler does not build", 1);
		}
		// (helder new: a project in an empty directory, a full one refused; the
		// typescript lane checks and builds what it writes)
		rmrf("bin/cli/new-app");
		expect(h, ["new", "bin/cli/new-app"], none, "created");
		if (!FileSystem.exists("bin/cli/new-app/src/main.tsx")) throw new Failed("helder new: no src/main.tsx");
		expect(h, ["new", "bin/cli/new-app"], none, "helder new: bin/cli/new-app is not empty", 2);
		run(h, ["build", "tests/cli/counter/Counter.hx"]);
		// (outside the checkout, no node_modules above it, a fresh cache, no
		// HXMC_RT_DIR from the launcher this runs under: helder's compiler,
		// alone in the cache, finds the platform package's runtime objects;
		// the compiler copied in, not built again)
		var tmp = (Sys.getEnv("RUNNER_TEMP") ?? Sys.getEnv("TMPDIR") ?? Sys.getEnv("TEMP") ?? "/tmp").split("\\").join("/");
		var fresh = '$tmp/helder-fresh-${Std.random(1 << 30)}', compiler = Path.directory(StringTools.trim(output(NODE, ["helder/tools/compiler/build.mjs", "--quiet"])));
		copy(compiler, '$fresh/cache/compiler/${Path.withoutDirectory(compiler)}');
		if (!HOST.startsWith("windows-")) run("chmod", ["-R", "+x", '$fresh/cache/compiler']);
		File.copy("tests/cli/counter/Counter.hx", '$fresh/Counter.hx');
		var here = Sys.getCwd(), cli = FileSystem.fullPath(h);
		Sys.setCwd(fresh);
		// (the directory made here, outside bin/: removed by removeTree, not rmrf)
		try run(cli, ["build", "Counter.hx"], ["HELDER_CACHE" => '$fresh/cache', "HXMC_RT_DIR" => ""]) catch (e:Failed) {
			Sys.setCwd(here);
			removeTree(fresh);
			throw e;
		}
		Sys.setCwd(here);
		removeTree(fresh);
		run(h, ["build", "--target", "web", "tests/cli/counter"]);
		// (its imports the browser's and WASI's only: no other system's library reached, #83)
		run(NODE, ["tests/cli/imports.mjs", "bin/web/Counter.wasm"]);
		for (f in ["Counter.html", "Counter.wasm", "helder/app/os/browser.mjs", "helder/engine/ui/imports.mjs"])
			if (!FileSystem.exists('bin/web/$f')) throw new Failed('helder build --target web: no bin/web/$f');
		// (helder.engine.text's page ships helder's Inter, whatever machine built it)
		if (!File.getContent("bin/web/Counter.html").contains('"fonts/Inter.ttf"') || !FileSystem.exists("bin/web/fonts/Inter.ttf"))
			throw new Failed("helder build --target web: no fonts/Inter.ttf in the page");
		expect(h, ["run", "tests/cli/tally", "--", "3"], new Map(), "v1 count=3");
		rmrf("bin/cli/project");
		copy("tests/cli/project", "bin/cli/project");
		mkdirs("bin/cli/project/node_modules");
		mkdirs("bin/cli/project/node_modules/helder");
		var src = [for (r in ROOTS) FileSystem.fullPath(r).split("\\").join("/")];
		File.saveContent("bin/cli/project/node_modules/helder/package.json", haxe.Json.stringify({name: "helder", haxe: {name: "helder", classPath: src}}));
		expect(h, ["run", "bin/cli/project"], new Map(), "hello from the project");
		expect(h, ["run", "bin/cli/project/src/app/Hello.hx"], new Map(), "hello from app.Hello, hello from the project");
		run(h, ["build", "bin/cli/project", "--target", "wasm32-wasi"]);
		wasi("bin/cli/project/bin/wasm32-wasi/cli-fixture.wasm");
		run(NODE, ["tests/cli/page-args.mjs"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-native", "native"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-nohost", "native-nohost"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-web", "web"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-exit", "exit"]);
		// (assets: a change sent, nothing built, behind the same handle; the page told)
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-asset", "asset"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-asset-nohost", "asset-nohost"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-asset-web", "asset-web"]);
		// (a CSS module: an edit swaps its sheet, nothing built)
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-css-module", "css-module"]);
		run(NODE, ["tests/cli/dev.mjs", h, "bin/cli/dev-css-module-ts", "css-module-ts"]);
	}

	static function devtools() {
		var h = helderCli();
		exe("bin/devtools/FrameCost", cps(["src", "tests/devtools"]).concat(["-main", "FrameCost", "-D", "hxmc.dev"]));
		run(exePath("bin/devtools/FrameCost", HOST), []);
		// (helder dev's compilation server on an empty hxmc cache of its own: with
		// one kept from an earlier run (CI's actions/cache), a parse error in a
		// module the server had from that cache came back at times as "Module
		// Pulse does not define type Pulse" at no position, not the error: hxmc's
		// to fix; the check of the error's position stands)
		rmrf("bin/devtools/hxmc-cache");
		mkdirs("bin/devtools/hxmc-cache");
		run(NODE, ["tests/devtools/devtools.mjs", h, "bin/devtools/console", "console"], ["HXMC_CACHE" => FileSystem.fullPath("bin/devtools/hxmc-cache")]);
	}

	// (tests/devtools/Browser.hx with its own endpoint, -D helder.devtools; on Linux in Xvfb)
	static function devtoolsClients() {
		// (a window's program: Linux's glibc build, as the window lane's)
		native('bin/devtools/$GFX_TARGET/Browser', cps(["src", "tests/devtools"]).concat(["-main", "Browser", "-D", "helder.devtools"]), GFX_TARGET);
		var browser = exePath('bin/devtools/$GFX_TARGET/Browser', GFX_TARGET);
		if (Sys.systemName() == "Linux") shell('$XVFB -a ${NODE} tests/devtools/clients.mjs $browser');
		else run(NODE, ["tests/devtools/clients.mjs", browser]);
	}

	static function declarations() {
		var check = ["helder/tools/tsc/api/declarations.mjs", "--check"];
		run(NODE, check);
		run(NODE, check.concat(["--cp", "tests/view", "TestTypeScript"]));
		run(NODE, check.concat(["--cp", "tests/typescript/platform", "PlatformTypeScript"]));
		run(NODE, check.concat(sceneTsPaths()).concat(["frames.FramesTypeScript"]));
	}

	// (each program run twice, the second from the first's snapshot)
	static function dev() {
		var os = cps(["src", "tests/os"]).concat(["-D", "hxmc.dev"]);
		var views = cps(["src", "tests/view"]).concat(["-D", "hxmc.dev"]);
		var snapshot = (file:String) -> ["HXMC_DEV_SNAPSHOT" => file];
		exe("bin/dev/HotCheck", os.concat(["-main", "HotCheck"]));
		exe("bin/dev/HotTestChanged", os.concat(["-main", "HotCheck", "-D", "hot_changed"]));
		run(exePath("bin/dev/HotCheck", HOST), ["save", "bin/dev/hot.snapshot"]);
		run(exePath("bin/dev/HotCheck", HOST), ["restore", "-"], snapshot("bin/dev/hot.snapshot"));
		expect(exePath("bin/dev/HotTestChanged", HOST), ["restore", "-"], snapshot("bin/dev/hot.snapshot"), "changed reset: its type changed");
		expect(exePath("bin/dev/HotTestChanged", HOST), ["restore", "-"], snapshot("bin/dev/hot.snapshot"), "dial reset: its initial value changed");
		interp(os, "HotCheck", ["save", "bin/dev/hot-eval.snapshot"]);
		interp(os, "HotCheck", ["restore", "-"], snapshot("bin/dev/hot-eval.snapshot"));
		exe("bin/dev/RefreshCheck", views.concat(["-main", "RefreshCheck"]));
		// (an effect's thrown value uncaught in a dev build: printed, exit code 1, not a crash: tests/headless/DevThrow.hx)
		exe("bin/dev/DevThrow", cps(["src", "tests/headless"]).concat(["-D", "hxmc.dev", "-main", "DevThrow"]));
		expect(exePath("bin/dev/DevThrow", HOST), [], [], "Uncaught exception: helder.engine.ui: <view> has no attribute flex-direction", 1);
		run(exePath("bin/dev/RefreshCheck", HOST), ["save", "bin/dev/refresh.snapshot"]);
		run(exePath("bin/dev/RefreshCheck", HOST), ["restore", "-"], snapshot("bin/dev/refresh.snapshot"));
		exe("bin/dev/RefreshTestChanged", views.concat(["-main", "RefreshCheck", "-D", "refresh_changed"]));
		expect(exePath("bin/dev/RefreshTestChanged", HOST), ["restore", "-"], snapshot("bin/dev/refresh.snapshot"), "main.tuned reset: its initial value changed");
		interp(views, "RefreshCheck", ["save", "bin/dev/refresh-eval.snapshot"]);
		interp(views, "RefreshCheck", ["restore", "-"], snapshot("bin/dev/refresh-eval.snapshot"));
		// (the dev loop's server, @hxmc/cli's dev.mjs, run by node with the compiler)
		var compiler = "node_modules/.bin/haxe";
		run(NODE, ["tests/os/dev/dev-web.mjs", compiler, "bin/dev/web"]);
		if (HOST.startsWith("linux-")) shell('$XVFB -a -s "-screen 0 640x480x24" $NODE tests/os/dev/dev-native.mjs $compiler bin/dev/native');
		else run(NODE, ["tests/os/dev/dev-native.mjs", compiler, "bin/dev/native"]);
		run(NODE, ["tests/os/dev/server-verify.mjs", compiler]);
		run(NODE, ["tests/os/dev/dev-verify.mjs", compiler, "Counter", "web"]);
		// (helder dev's asset reload in the page: the same Image, no swap)
		run(NODE, ["tests/os/dev/dev-asset.mjs", helderCli(), "bin/dev/asset"]);
	}

	// (Linux: under Xvfb, a Windows build's Wine too)
	static function devHost() {
		run(NODE, ["tests/os/dev/dev-args.mjs", "node_modules/.bin/haxe", "bin/dev-args"]);
		var targets = [HOST].concat([for (t in (Sys.getEnv("DEV_HOST_TARGETS") ?? "").split(",")) if (t != "" && t != HOST) t]);
		for (t in targets) {
			var args = 'tests/os/dev/dev-host.mjs node_modules/.bin/haxe bin/dev-host/$t $t';
			if (HOST.startsWith("linux-")) shell('$XVFB -a -s "-screen 0 640x480x24" $NODE $args') else run(NODE, args.split(" "));
		}
		// (macOS: helder dev's hello world in a window, each edit timed to the frame presented)
		if (HOST.startsWith("macos-")) run(NODE, ["tests/cli/window.mjs", helderCli(), "bin/cli/dev-window"]);
	}

	static function compilerWeb() {
		run(NODE, ["helder/tools/compiler/web/build.mjs", "bin/compiler-web"]);
		run(NODE, ["tests/compiler-web/node.mjs", "bin/compiler-web"]);
		run(NODE, ["tests/compiler-web/browser.mjs", "bin/compiler-web"]);
	}
}
