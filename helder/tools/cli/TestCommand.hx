package helder.tools.cli;

import helder.tools.compiler.Roots;
import helder.core.compiler.Os;
import helder.tools.cli.Style.Tone;
import haxe.io.Path;
import helder.core.async.*;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// `helder test`: the project's `*.test.hx` files (under src/ and tests/ and
// its class paths, or a directory named, not bin/ or node_modules/), built
// into one program with helder.tools.test's runner and run, on the host,
// wasm32-wasi (node) or Eval; its `*.test.ts` and `*.test.tsx` files into
// another, by helder's compiler (helder/test: its main, bin/test/ts/main.ts,
// imports each file after telling the runner its name), on the host and
// wasm32-wasi (TypeScript does not run on Eval).
// Eval (interp) only for the files that opt in: `@:test.interp` on their
// `tests()` (code that runs at compile time: macros); the rest is shipped
// natively and as wasm only, and may use what Eval has not (hxmc.unsafe,
// helder.app.os's windows).
//
// Haxe takes no dot in a module's name, so each file is linked (Link) into
// bin/test/src under its package's directories as `Foo_test.hx`, and a
// generated main (bin/test/src/HelderTestMain.hx; interp's
// HelderTestInterp.hx, the files that opt in) calls each one's
// module-level `tests()`. The compiler's output and the program's are
// written with the real paths again (the content, so the positions, are
// the same). Several targets' builds at once, then each run in turn
// (once).
class TestCommand {
	// (--out's: the links, the mains, the builds, the properties' store)
	static var out = "bin/test";
	public static var GEN = "bin/test/src";
	// (a test file's opt-in to interp: on its tests())
	public static final INTERP = ~/^\s*@:test\.interp\b/m;

	@:coroutine public static function run(task:Node, o:Options):Int {
		var filters = o.positionals, targets = o.targets, watch = o.has("watch"), runner = [];
		for (x in o.own) switch x.key {
			case "test-name-pattern": runner = runner.concat(["-t", x.value]);
			case "update-snapshots": runner.push("-u");
			case "timeout": runner = runner.concat(["--timeout", x.value]);
			case _:
		}
		if (o.out != null) {
			out = norm(o.out);
			GEN = '$out/src';
			TS_MAIN = '$out/ts/main.ts';
		}
		// (the test programs' store, helder.tools.test.Property's)
		if (out != "bin/test") Sys.putEnv("HELDER_PROPERTY_STORE", '$out/properties');
		// (the runner's colours and symbols: its output is a pipe here)
		if (Term.outColor) runner.push("--color");
		if (Term.outColor && Style.unicode) runner.push("--unicode");
		Term.out(Style.header("test", [targets.join(", ")]));
		var p = new Project(o.positionals);
		// (TypeScript test files: helder's compiler, built first if needed)
		if (Lambda.exists(try p.testFiles() catch (_:Dynamic) [], f -> f.ts == true)) try Compiler.typescript(p.helder) catch (err:Dynamic) {
			Term.err(Style.usage('helder test: $err'));
			return 1;
		}
		if (!watch) return once(p, filters, targets, runner, null);
		var compiler = Compiler.start();
		var server = compiler?.port;
		if (compiler == null) Term.err(Style.status("warning", Warn, "no compilation server (each build from the module cache)"));
		// (ctrl-c, SIGTERM: the compilation server stopped too)
		task.async(_ -> {
			var sig = Signals.next([ProcessSignal.SIGINT, ProcessSignal.SIGTERM]);
			if (compiler != null) compiler.process.stop();
			Sys.exit(128 + sig);
		});
		var w = new PollWatcher(p.watched(), 0.2, 0.1, path -> {
			var n = Path.withoutDirectory(path);
			return n == "bin" || n == "node_modules" || n.startsWith(".") || n.endsWith(".snap");
		});
		while (true) {
			once(p, filters, targets, runner, server);
			Term.out("");
			Term.out(Style.status("watching", Info, Style.dim("ctrl-c to stop")));
			var changed = w.next();
			Term.out("");
			Term.out(Style.status("changed", Quiet, changed.length == 1 ? changed[0] : changed.length + " files"));
		}
		return 0;
	}

	// one run: found, linked, built and run for each target; the exit code
	@:coroutine static function once(p:Project, filters:Array<String>, targets:Array<String>, runner:Array<String>, server:Null<Int>):Int {
		var files = try p.testFiles() catch (e:haxe.Exception) {
			Term.err(Style.usage('helder test: ${e.message}'));
			return 1;
		}
		// (the filters that are part of a path pick files; the rest names)
		// (a filter that is a path, there or written as one, is a path even
		// when no test file is under it: a warning, not a name)
		var paths = filters.filter(f -> Lambda.exists(files, t -> t.real.contains(norm(f))) || FileSystem.exists(norm(f)) || norm(f).contains("/"));
		var names = filters.filter(f -> !paths.contains(f));
		for (f in paths) if (!Lambda.exists(files, t -> t.real.contains(norm(f))))
			Term.err(Style.status("warning", Warn, 'helder test: no test file under $f'));
		if (paths.length > 0) files = files.filter(t -> Lambda.exists(paths, f -> t.real.contains(norm(f))));
		for (n in names) runner = runner.concat(["-n", n]);
		if (files.length == 0) {
			Term.err(Style.usage("helder test: no *.test.hx or *.test.ts(x) files" + (paths.length > 0 ? " match " + paths.join(" ") : " under " + p.roots.join(", "))));
			return 1;
		}
		// (a /regex/ -t: the runner given EReg)
		var regex = false;
		for (i in 0...runner.length - 1)
			if (runner[i] == "-t" && runner[i + 1].length > 2 && runner[i + 1].startsWith("/") && runner[i + 1].endsWith("/")) regex = true;
		var ts = files.filter(f -> f.ts == true);
		files = files.filter(f -> f.ts != true);
		generate(files, regex, p.helder);
		writeTypescriptMain(ts, p.helder);
		var map = new Mapper(files);
		var cp = Compiler.markup(p.defines);
		for (c in p.classPaths(files).concat([GEN])) cp = cp.concat(["-cp", c]);
		// (each target's build then its run, its TypeScript program's first)
		var steps:Array<Step> = [];
		for (t in targets) {
			if (ts.length > 0 && t != "interp") steps.push({target: t, ts: true});
			if (files.length == 0 && t != "interp") continue;
			// (interp: the files that opt in, else a line, not a failure)
			steps.push({target: t, ts: false, none: t == "interp" && !Lambda.exists(files, f -> f.interp)});
		}
		// (several builds and no compilation server: compiled at once, each
		// by a process of its own (the module cache's files are written
		// beside and renamed into place: hxmc.CacheStore), their output kept
		// and shown in its turn as it would have come; then run one after
		// the other, in order. --watch's server takes a request at a time:
		// one after the other. HELDER_TEST_JOBS: at most that many at once)
		var jobs = Lambda.count(steps, s -> s.none != true);
		var width = Std.parseInt(Sys.getEnv("HELDER_TEST_JOBS") ?? "") ?? 4;
		var built:Array<Null<Built>> = [for (_ in steps) null];
		if (server == null && jobs > 1 && width > 1) {
			var next = 0;
			Term.spin("building the tests for " + [for (s in steps) if (s.none != true) s.ts ? s.target + " (TypeScript)" : s.target].join(", "));
			Async.scope(task -> {
				for (_ in 0...width)
					task.async(_ -> while (next < steps.length) {
						var i = next++;
						var s = steps[i];
						if (s.none != true) built[i] = s.ts ? buildTypescript(s.target, p, runner, map, server, true) : build(s.target, p, cp, runner, map, server, true);
					});
				null;
			});
			Term.done();
		}
		var results = [], failed = false, ran = new Map<String, Int>();
		for (i in 0...steps.length) {
			var s = steps[i], t = s.target;
			if (s.none == true) {
				var none = "no test file opts in (@:test.interp on its tests())";
				Term.out("");
				Term.out(Style.status("interp", Quiet, none));
				results.push(Style.status(t, Quiet, none));
				continue;
			}
			var b = built[i] ?? (s.ts ? buildTypescript(t, p, runner, map, server, false) : build(t, p, cp, runner, map, server, false));
			var r = finish(b, p, runner, map);
			results.push(Style.status(b.target, r.ok ? Ok : Fail, r.summary));
			if (!r.ok) failed = true;
			var n = 0, counts = ~/(\d+) (pass|skip|fail)/g;
			counts.map(r.summary, m -> {
				n += Std.parseInt(m.matched(1)) ?? 0;
				"";
			});
			ran.set(t, (ran.get(t) ?? 0) + n);
		}
		// (filters that pick no test, on a target that built: a failure, not "0 tests")
		var picked = names.length > 0 || runner.contains("-t");
		if (picked && !failed) for (t => n in ran) if (n == 0) {
			Term.err(Style.status("error", Fail, 'helder test: no test on $t matches ' + filters.join(" ")));
			failed = true;
		}
		if (targets.length > 1) {
			Term.out("");
			for (r in results) Term.out(r);
		}
		return failed ? 1 : 0;
	}

	// (the assets the tests name, helder.app.asset's: natively built into the
	// executable, for wasm copied beside it in bin/test/assets/; built again
	// when what was built in was not what the tests use: AssetStep)
	@:coroutine static function assets(words:Array<String>, exe:String, target:String, map:Mapper, what:String, b:Output, hold:Bool):Output {
		var roots = [for (i in 0...words.length - 1) if (words[i] == "-cp") words[i + 1]].concat(["."]);
		if (b.code != 0 || AssetStep.after(exe, target, roots, false)) return b;
		var again = Output.of(Compiler.tool(), words, map, what, hold);
		again.prepend(b);
		if (again.code == 0) AssetStep.after(exe, target, roots, false);
		return again;
	}

	// a target's build (interp's: built and run by the compiler, Eval);
	// hold: its output kept for finish, nothing printed (one of several at once)
	@:coroutine static function build(t:String, p:Project, cp:Array<String>, runner:Array<String>, map:Mapper, server:Null<Int>, hold:Bool):Built {
		// (helder.engine.text's own engine: the same glyphs and pixels on every OS, helder.engine.text.Shaping)
		var connect = (server == null ? [] : ["--connect", Std.string(server)]).concat(["-D", "helder.text.engine=helder"]);
		var t0 = haxe.Timer.stamp();
		switch t {
			case "interp":
				if (!hold) interpHeader();
				var out = Output.of(Compiler.tool(), cp.concat(["--run", "HelderTestInterp"]).concat(runner), map, "building and running the tests on interp", hold);
				return {target: t, label: t, exe: null, wasm: false, output: out, seconds: haxe.Timer.stamp() - t0, held: hold};
			case "wasm":
				var exe = '$out/test.wasm';
				var words = connect.concat(cp).concat(AssetStep.define(exe)).concat(["-main", "HelderTestMain", "-D", "hxmc.target=wasm32-wasi", "--custom-target", 'hxmc=$exe']).concat(Os.define("wasm32-wasi"));
				var what = "building the tests for wasm";
				var b = assets(words, exe, "wasm32-wasi", map, what, Output.of(Compiler.tool(), words, map, what, hold), hold);
				return {target: t, label: "wasm", exe: exe, wasm: true, output: b, seconds: haxe.Timer.stamp() - t0, held: hold};
			case _:
				var exe = Sys.systemName() == "Windows" ? '$out/host.exe' : '$out/host';
				// (Linux: the dynamic glibc mode, as helder build's: tests of helder.app.os link the system's libraries)
				var mode = Sys.systemName() == "Linux" ? ["-D", "hxmc.libc=glibc"] : [];
				var words = connect.concat(cp).concat(AssetStep.define(exe)).concat(["-main", "HelderTestMain", "--custom-target", 'hxmc=$exe']).concat(mode).concat(Os.define(Compiler.hostTarget()));
				var what = "building the tests for host";
				var b = assets(words, exe, Compiler.hostTarget(), map, what, Output.of(Compiler.tool(), words, map, what, hold), hold);
				return {target: t, label: "host", exe: exe, wasm: false, output: b, seconds: haxe.Timer.stamp() - t0, held: hold};
		}
	}

	static function interpHeader() {
		Term.out("");
		Term.out(Style.status("running", Info, "interp" + Style.dim(Style.sep() + "built and run by the compiler (Eval)")));
	}

	// the TypeScript test files' program (bin/test/ts/main.ts), built by
	// helder's compiler and run as the Haxe one is
	@:coroutine static function buildTypescript(t:String, p:Project, runner:Array<String>, map:Mapper, server:Null<Int>, hold:Bool):Built {
		var connect = (server == null ? [] : ["--connect", Std.string(server)]).concat(["-D", "helder.text.engine=helder"]);
		var wasm = t == "wasm";
		var exe = wasm ? '$out/ts.wasm' : Sys.systemName() == "Windows" ? '$out/ts-host.exe' : '$out/ts-host';
		var target = (wasm ? ["-D", "hxmc.target=wasm32-wasi"] : Sys.systemName() == "Linux" ? ["-D", "hxmc.libc=glibc"] : []).concat(Os.define(wasm ? "wasm32-wasi" : Compiler.hostTarget()));
		var words = connect.concat(Compiler.markup(p.defines)).concat(Roots.cps(p.helder)).concat(AssetStep.define(exe)).concat([
			"-main", "helder.js.Seed", "-D", "helder.typescript=" + FileSystem.fullPath(TS_MAIN), "-D", "helder.root=" + FileSystem.fullPath(".").split("\\").join("/"),
			"--custom-target", 'hxmc=$exe'
		]).concat(target);
		var t0 = haxe.Timer.stamp();
		var what = 'building the TypeScript tests for ${wasm ? "wasm" : "host"}';
		var b = assets(words, exe, wasm ? "wasm32-wasi" : Compiler.hostTarget(), map, what, Output.of(Compiler.tool(), words, map, what, hold), hold);
		return {target: t + " ts", label: '${wasm ? "wasm" : "host"} (TypeScript)', exe: exe, wasm: wasm, output: b, seconds: haxe.Timer.stamp() - t0, held: hold};
	}

	// a build's output shown (when it was kept), then the program run; its result
	@:coroutine static function finish(b:Built, p:Project, runner:Array<String>, map:Mapper):{ok:Bool, summary:String} {
		var exe = b.exe;
		if (exe == null) {
			// (interp: built and run, its output the run's)
			if (b.held) interpHeader();
			b.output.replay();
			return {ok: b.output.code == 0, summary: b.output.summary() + ' (${secs(b.seconds)} built and run)'};
		}
		b.output.replay();
		if (b.output.code != 0) return buildFailed(b.target, b.seconds);
		Term.out("");
		Term.out(Style.status("built", Ok, '${b.label} in ${Style.bold(secs(b.seconds))}' + Style.dim(Style.sep() + kb(exe))));
		var t1 = haxe.Timer.stamp();
		var out = b.wasm ? Output.of(Sys.getEnv("NODE") ?? "node", ["--no-warnings", "--no-turbo-fast-api-calls", "--stack-size=65500", Roots.tools(p.helder) + "/helder/tools/test/wasi.mjs", exe].concat(runner), map) : Output.of(exe, runner, map);
		return {ok: out.code == 0, summary: out.summary() + ' (${secs(b.seconds)} build, ${secs(haxe.Timer.stamp() - t1)} run)'};
	}

	public static var TS_MAIN = "bin/test/ts/main.ts";

	// the TypeScript tests' main: for each file, a module telling the runner
	// its name (bin/test/ts/file<i>.ts), then the file itself, imported (ES
	// modules run in the order imported: a file's top level registers its
	// tests in its group); then the run
	static function writeTypescriptMain(files:Array<TestFile>, helder:String) {
		if (files.length == 0) return;
		var dir = Path.directory(TS_MAIN);
		mkdirs(dir);
		var runner = Path.join([FileSystem.fullPath(Roots.tools(helder)), "helder/tools/test/Script.hx"]).split("\\").join("/");
		var at = FileSystem.fullPath(dir).split("\\").join("/");
		if (!~/^[A-Za-z]:/.match(runner) || runner.substr(0, 2) == at.substr(0, 2))
			runner = "./" + Link.relative(runner, at);
		var importRunner = 'import {Script} from "${lit(runner)}"';
		var main = ["// `helder test`'s runner for the TypeScript test files, in order"];
		for (i in 0...files.length) {
			var f = files[i];
			save('$dir/file$i.ts', '$importRunner\nScript.file("${lit(f.real)}");\n');
			main.push('import "./file$i";');
			var up = [for (_ in 0...dir.split("/").length) ".."].join("/");
			var rel = f.real.startsWith("/") || ~/^[A-Za-z]:/.match(f.real) ? f.real : '$up/' + f.real;
			main.push('import "${lit(~/\.tsx?$/.replace(rel, ""))}";');
		}
		main.push(importRunner);
		main.push("Script.run();");
		save(TS_MAIN, main.join("\n") + "\n");
	}

	// (written only when it changed: the module cache keeps it)
	static function save(path:String, text:String)
		if (!FileSystem.exists(path) || File.getContent(path) != text) File.saveContent(path, text);

	static function buildFailed(t:String, seconds:Float):{ok:Bool, summary:String} {
		Term.err(Style.status("failed", Fail, '$t: the build failed in ${secs(seconds)}'));
		return {ok: false, summary: "the build failed"};
	}

	// the links, stale ones removed, and the main (written only when it changed:
	// the module cache keeps it)
	static function generate(files:Array<TestFile>, regex:Bool, helder:String) {
		var wanted = [for (f in files) f.linked => true];
		function clean(dir:String)
			for (n in (try FileSystem.readDirectory(dir) catch (_:Dynamic) [])) {
				var p = '$dir/$n';
				if (FileSystem.isDirectory(p)) clean(p) else if (n.endsWith("_test.hx") && !wanted.exists(p)) FileSystem.deleteFile(p);
			}
		clean(GEN);
		// (a project of TypeScript tests only links none: the directory made for the mains all the same)
		mkdirs(GEN);
		for (f in files) {
			mkdirs(Path.directory(f.linked));
			Link.make(f.real, f.linked);
		}
		var font = Link.relative(FileSystem.fullPath((Roots.dirs(helder, "engine/text")[0] ?? '$helder/helder/engine/text') + "/fonts/Inter.ttf"), FileSystem.fullPath("."));
		writeMain("HelderTestMain", files, regex, font);
		writeMain("HelderTestInterp", files.filter(f -> f.interp), regex, font);
	}

	// (on wasm, which has no system fonts, helder's Inter added first: the
	// tests that lay out text have a font whatever ran before them; font: its
	// path from the working directory, the one directory WASI opens)
	static function writeMain(name:String, files:Array<TestFile>, regex:Bool, font:String) {
		var main = ["// `helder test`'s runner: the test files linked here, in order", 'class $name {', "\tstatic function main() {",
			'\t\t#if (hxmc.target == "wasm32-wasi") helder.engine.text.SystemFonts.get().add(sys.io.File.getBytes("${lit(font)}")); #end'];
		for (f in files)
			main.push('\t\thelder.tools.test.Runner.add("${lit(f.real)}", "${lit(f.linked)}", ' + '${f.module}.tests);');
		if (regex) main.push('\t\thelder.tools.test.Runner.regex = p -> {\n\t\t\tvar r = new EReg(p, "");\n\t\t\ts -> r.match(s);\n\t\t};');
		main = main.concat(["\t\thelder.tools.test.Runner.run();", "\t}", "}", ""]);
		var text = main.join("\n"), path = '$GEN/$name.hx';
		if (!FileSystem.exists(path) || File.getContent(path) != text) File.saveContent(path, text);
	}

	// (a filter as the files' paths are: relative to the working directory)
	static function norm(p:String):String {
		p = p.split("\\").join("/");
		var cwd = FileSystem.fullPath(".").split("\\").join("/") + "/";
		if (p.startsWith(cwd)) p = p.substr(cwd.length);
		return p.startsWith("./") ? p.substr(2) : p;
	}

	// (a path in a Haxe string literal: a Windows path's backslashes escaped)
	static function lit(s:String):String
		return s.split("\\").join("\\\\").split('"').join('\\"');

	static function secs(s:Float):String
		return Math.round(s * 100) / 100 + "s";

	static function kb(path:String):String
		return FileSystem.exists(path) ? Math.round(FileSystem.stat(path).size / 1024) + " KB" : "-";

	public static function mkdirs(dir:String)
		if (dir != "" && !FileSystem.exists(dir)) {
			mkdirs(Path.directory(dir));
			FileSystem.createDirectory(dir);
		}

	// a file, or a directory and everything under it
	public static function rmrf(path:String) {
		if (!FileSystem.exists(path)) return;
		if (FileSystem.isDirectory(path)) {
			for (n in FileSystem.readDirectory(path)) rmrf('$path/$n');
			FileSystem.deleteDirectory(path);
		} else FileSystem.deleteFile(path);
	}
}

// (a target's place in the run: its TypeScript program's, or none: interp
// without a file that opts in)
typedef Step = {
	target:String,
	ts:Bool,
	?none:Bool,
}

// a target's build: its output (held: kept until finish shows it), its
// time; exe null for interp (built and run by the compiler)
typedef Built = {
	// (the results' name: host, wasm ts)
	target:String,
	// (the built line's: host, wasm (TypeScript))
	label:String,
	exe:Null<String>,
	wasm:Bool,
	output:Output,
	seconds:Float,
	held:Bool,
}

typedef TestFile = {
	// helder/tools/test/Equal.test.hx, bin/test/helder/tools/test/Equal_test.hx, helder.tools.test.Equal_test
	real:String,
	linked:String,
	module:String,
	// (it opts in to interp: @:test.interp)
	interp:Bool,
	// a .test.ts or .test.tsx file (helder/test: the TypeScript tests' program)
	?ts:Bool,
}

// The project in the working directory: its class paths (package.json's
// "haxe": {"classPath"}, else src), the roots searched for test files
// (those and src/, tests/), helder's own src/ (this checkout's, else
// node_modules/helder's, else beside the program).
class Project {
	public final classPath:Array<String>;
	public final roots:Array<String>;
	public final helder:String;
	// package.json's "helder": {"defines"} as -D words
	public final defines:Array<String>;

	// (named: a directory under no root searched too, its own root)
	public function new(?named:Array<String>) {
		var cps = [], words = [];
		try {
			var json:Dynamic = haxe.Json.parse(File.getContent("package.json"));
			var c:Dynamic = json.haxe?.classPath;
			var d:Dynamic = json.helder?.defines;
			if (d != null) for (k in Reflect.fields(d)) words = words.concat(["-D", '$k=${Reflect.field(d, k)}']);
			if (c is String) cps.push(c) else if (c is Array) cps = cps.concat(c);
		} catch (_:Dynamic) {}
		if (cps.length == 0) cps.push("src");
		defines = words;
		classPath = [for (c in cps) clean(c)];
		roots = [];
		for (r in classPath.concat(["src", "tests"]))
			if (!roots.contains(r) && FileSystem.exists(r) && FileSystem.isDirectory(r)) roots.push(r);
		for (n in named ?? []) {
			var d = clean(n);
			if (d != "" && d != "." && FileSystem.exists(d) && FileSystem.isDirectory(d) && root(d + "/x") == null && !roots.contains(d)) roots.push(d);
		}
		var beside = Path.directory(Sys.programPath()) + "/../..";
		helder = [for (h in [".", "node_modules/helder", beside]) Roots.find(h, "helder/app/dev/Hot.hx")].filter(r -> r != null)[0] ?? "src";
	}

	static function clean(p:String):String {
		p = p.split("\\").join("/");
		while (p.endsWith("/")) p = p.substr(0, p.length - 1);
		return p.startsWith("./") ? p.substr(2) : p;
	}

	// (a TypeScript test file: Foo.test.ts, Foo.test.tsx)
	static function isTypescript(name:String):Bool
		return name.endsWith(".test.ts") || name.endsWith(".test.tsx");

	// the directories a change in which runs the tests again
	public function watched():Array<String>
		return roots.copy();

	// the class paths of a build: the project's, helder's, each test file's root
	public function classPaths(files:Array<TestFile>):Array<String> {
		var out = classPath.copy();
		if (!out.contains(helder)) out.push(helder);
		for (f in files) {
			var r = root(f.real);
			if (r != null && !out.contains(r)) out.push(r);
		}
		return out;
	}

	// (the longest root a path is under)
	function root(path:String):Null<String> {
		var best:Null<String> = null;
		for (r in roots) if (path.startsWith(r + "/") && (best == null || r.length > best.length)) best = r;
		// (the checkout's own root, ".": every relative path's not under another)
		return best ?? (roots.contains(".") && !path.startsWith("/") && !path.startsWith("../") ? "." : null);
	}

	// every test file, sorted; an error for one whose package line is not its directory's
	public function testFiles():Array<TestFile> {
		var found = [];
		function walk(dir:String)
			for (n in (try FileSystem.readDirectory(dir) catch (_:Dynamic) [])) {
				if (n == "bin" || n == "node_modules" || n.startsWith(".")) continue;
				var p = dir == "." ? n : '$dir/$n';
				// (a root under another: walked as its own)
				if (FileSystem.isDirectory(p)) { if (!roots.contains(p)) walk(p); } else if ((n.endsWith(".test.hx") || isTypescript(n))
					&& !found.contains(p)) found.push(p);
			}
		for (r in roots) walk(r);
		found.sort(Reflect.compare);
		var out:Array<TestFile> = [];
		var seen = new Map<String, String>();
		for (p in found) {
			if (isTypescript(p)) {
				out.push({real: p, linked: p, module: "", interp: false, ts: true});
				continue;
			}
			var r = root(p);
			var dirs = Path.directory(r == "." ? p : p.substr(r.length + 1));
			var pack = dirs == "" ? "" : dirs.split("/").join(".");
			var declared = ~/^\s*package\s+([\w.]*)\s*;/m;
			var content = File.getContent(p);
			var have = declared.match(content) ? declared.matched(1) : "";
			if (have != pack)
				throw '$p: package ${have == "" ? "(none)" : have}, but its directory under $r/ makes it ${pack == "" ? "(none)" : pack}';
			var name = Path.withoutDirectory(p);
			name = name.substr(0, name.length - ".test.hx".length) + "_test";
			var module = pack == "" ? name : '$pack.$name';
			// (the same module from two roots)
			if (seen.exists(module)) throw '$p: the same module as ${seen.get(module)}';
			seen.set(module, p);
			out.push({
				real: p,
				linked: '${TestCommand.GEN}/' + (dirs == "" ? "" : dirs + "/") + name + ".hx",
				module: module,
				interp: TestCommand.INTERP.match(content)
			});
		}
		return out;
	}
}

// A linked file's paths written as the real one's, in the compiler's and the
// program's output (relative and absolute)
class Mapper {
	final pairs:Array<{from:String, to:String}> = [];

	public function new(files:Array<TestFile>) {
		var cwd = Sys.getCwd().split("\\").join("/");
		if (!cwd.endsWith("/")) cwd += "/";
		for (f in files) {
			pairs.push({from: cwd + f.linked, to: f.real});
			pairs.push({from: f.linked, to: f.real});
		}
	}

	public function apply(line:String):String {
		if (!line.contains("_test.hx")) return line;
		for (p in pairs) line = line.split(p.from).join(p.to);
		return line;
	}
}

// A child's output, streamed (mapped) as it comes, and its exit code
class Output {
	public var code = 0;
	public final lines:Array<String> = [];

	function new() {}

	// (spin: the spinner's text while it runs, the compiler's messages
	// readable; hold: nothing printed, the lines kept for replay)
	// (a build or a tests' run: under a slot of the machine's job limit, Slots)
	@:coroutine public static function of(cmd:String, args:Array<String>, map:Mapper, ?spin:String, hold = false):Output {
		var slot = Compiler.slot();
		var o = try run(cmd, args, map, spin, hold, slot != null) catch (e:haxe.Exception) {
			slot?.release();
			throw e;
		}
		slot?.release();
		return o;
	}

	@:coroutine static function run(cmd:String, args:Array<String>, map:Mapper, spin:Null<String>, hold:Bool, held:Bool):Output {
		var o = new Output();
		var p = try new Process(cmd, args, held ? {env: Compiler.held()} : null) catch (e:haxe.Exception) {
			Term.err(Style.usage('helder test: $cmd: ${e.message}'));
			o.code = 127;
			return o;
		}
		p.closeStdin();
		o.diagnostics = spin != null;
		if (hold) o.held = [];
		var d = spin == null || hold ? null : new Diagnostics();
		if (spin != null && !hold) Term.spin(spin);
		Async.scope(task -> {
			task.async(_ -> o.pipe(p.stdout, false, map, d));
			task.async(_ -> o.pipe(p.stderr, true, map, d));
			null;
		});
		o.code = p.wait();
		if (!hold) Term.done();
		p.close();
		return o;
	}

	// (held: the lines as they came, each with its stream; diagnostics:
	// the compiler's, shown readable)
	var held:Null<Array<{line:String, err:Bool}>> = null;
	var diagnostics = false;

	@:coroutine function pipe(s:Stream.Source, err:Bool, map:Mapper, d:Null<Diagnostics>) {
		var r = new Reader(s), line;
		while ((line = r.readLine()) != null) {
			line = map.apply(line);
			lines.push(Style.strip(line));
			if (held != null) {
				held.push({line: line, err: err});
				continue;
			}
			if (d != null) line = d.line(line);
			if (err) Term.err(line) else Term.out(line);
		}
	}

	// the lines kept, printed as they would have been
	public function replay() {
		var h = held;
		if (h == null) return;
		held = null;
		var d = diagnostics ? new Diagnostics() : null;
		for (l in h) {
			var line = d != null ? d.line(l.line) : l.line;
			if (l.err) Term.err(line) else Term.out(line);
		}
	}

	// an earlier run's lines before this one's (a build made again: both shown)
	public function prepend(o:Output) {
		var h = held, before = o.held;
		if (h != null && before != null) held = before.concat(h);
		for (i in 0...o.lines.length) lines.insert(i, o.lines[i]);
	}

	// "3 pass, 1 fail", from the runner's summary
	public function summary():String {
		var out = [];
		var re = ~/^ (\d+) (pass|skip|fail)$/;
		for (l in lines) if (re.match(l)) out.push(re.matched(1) + " " + re.matched(2));
		return out.length > 0 ? out.join(", ") : 'exit code $code';
	}
}
