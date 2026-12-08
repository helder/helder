package helder.tools.tsc;

import helder.tools.compiler.Roots;
import haxe.io.Path;
import sys.FileSystem;
import helder.tools.compiler.Compiler;
import helder.tools.tsc.check.Project;
import helder.tools.tsc.ir.Verifier;
import helder.tools.tsc.ir.TextIR;
import helder.tools.tsc.lower.Api;
import helder.tools.tsc.lower.Frontend as Lowering;
import core.TType.ModuleType;

using StringTools;

// The TypeScript frontend of helder's compiler (helder.tools.compiler.Compiler's
// plugin): a build given `-D helder.typescript=<entry.ts>` also checks that
// program with tsgo and lowers it straight into the program's IR, after the
// Haxe side (helder.js, the JavaScript runtime, and whatever it
// uses) is lowered and before code generation.
//
// Its short form: `<compiler> <entry.ts> [-o out] [--target t]
// [-D name[=value]] [--cp dir] [--dump-ir file] [--roundtrip-ir] [--coverage]`;
// `<compiler> --declarations ...` the declaration files' generator's (Generator).
class Frontend implements helder.tools.compiler.Plugin {
	public static inline var DEFINE = "helder.typescript";

	public function new() {}

	// what the build's start made of the TypeScript program: it checked, the
	// API its declaration files declare (or the error the check gave, reported
	// where the build would have lowered it)
	var prepared:Null<{project:Null<Project>, api:Null<Api>, error:Null<String>}> = null;

	public function beforeTyping(com:context.Common.CommonContext, actx:compiler.ParsedArg.ArgContext) {
		prepared = null;
		if (Compiler.option(com, Generator.DEFINE) != null) Generator.begin(com);
		var entry = Compiler.option(com, DEFINE) ?? "";
		if (entry != "" && com.platform.match(CustomTarget("hxmc"))) prepared = prepare(com, actx, entry);
	}

	public function owns(com:context.Common.CommonContext):Bool
		return core.Define.rawDefined(com.defines, DEFINE);

	public function generate(com:context.Common.CommonContext) {
		var entry = core.Define.rawDefinedValueSafe(com.defines, DEFINE, "");
		if (entry == "") hxmc.Main.generate(com, com.file) else lower(com, entry);
	}

	// The program checked (tsgo), and the declaration classes of the modules
	// its declaration files declare (helder's API: lower.Api) added to the
	// build: typed, each makes its part of the manifest the lowering reads
	// (helder.tools.tsc.api.Manifest). The build's main is the runtime's
	// seed, as the short form's.
	function prepare(com:context.Common.CommonContext, actx:compiler.ParsedArg.ArgContext, entry:String) {
		phase("start");
		var project:Null<Project> = null, api:Null<Api> = null, error:Null<String> = null;
		try {
			// (helder's declaration files as its Haxe types make them, before tsgo reads them)
			Generator.ensure(source());
			helder.tools.tsc.check.HaxeModules.source = source();
			phase("declarations");
			var root = Compiler.option(com, "helder.root") ?? "";
			project = Project.check(entry, Path.join([source(), "helder/js/globals.d.ts"]), root == "" ? Sys.getCwd() : root, p -> api = new Api(p));
			// (the Haxe modules it imports: their class paths the build's, as
			// Compiler.addClassPath would; this build's own, not an init macro's:
			// those are in every module's key in hxmc's module cache)
			for (cp in project.hx.cps) classPath(com, cp);
			if (project.hx.modules.length > 0) actx.configMacros.push('helder.tools.tsc.api.Libraries.allow(${haxe.Json.stringify(project.hx.modules)})');
			var css = [for (m in project.css.active) m.files[0]];
			if (css.length > 0) {
				actx.configMacros.push('helder.engine.css.CssModule.defineTypeScript(${haxe.Json.stringify(css)})');
				actx.classes.push(new core.Globals.GlobalTypePath(["helder", "js"], "CssModuleKeep"));
				var cssSlots = project.css.slots();
				if (cssSlots.tokens.length > 0)
					actx.configMacros.push('helder.engine.ui.CompiledStyles.defineSlots(${haxe.Json.stringify(cssSlots)})');
			}
			// (its literal style attributes: each renderer's, made when typed, helder.tools.tsc.api.Styles)
			var styles = helder.tools.tsc.lower.Tsx.styles(project);
			if (styles.length > 0) actx.configMacros.push('helder.tools.tsc.api.Styles.define(${haxe.Json.stringify(styles)})');
			phase("check (tsgo)");
			// (the runtime's groups it installs: World's report follows them, not Seed.main's every installer)
			function given(d:String):Array<String> {
				var v = Compiler.option(com, d) ?? "";
				return v == "" || v == "1" ? [] : [for (g in v.split(",")) if (StringTools.trim(g) != "") StringTools.trim(g)];
			}
			var installs = helder.tools.tsc.lower.Features.of(project, given("helder.include"), given("helder.exclude"));
			core.Define.rawDefineValue(com.defines, "helder.installs", installs.length == 0 ? "-" : installs.join(","));
			// (the built-ins' members it installs: those it names, helder.js.Named)
			var names = helder.tools.tsc.lower.Features.names(project, installs);
			if (names != null) core.Define.rawDefineValue(com.defines, "helder.names", names.join(","));
			// (eval or Function of source: the interpreter in the seed, Seed.libInstallEval)
			if (installs.indexOf("Eval") >= 0) core.Define.rawDefine(com.defines, "helder.eval");
			// (Web Workers: the worker runtime in the seed, Seed.libInstallDomWorker)
			if (installs.indexOf("DomWorker") >= 0) core.Define.rawDefine(com.defines, "helder.worker");
			// (its assets' files bundled: the executable's resources are the build's before it is typed)
			helder.tools.tsc.lower.TsAssets.bundle(com, project);
		} catch (e:Dynamic) {
			if (Sys.getEnv("HELDER_TS_DEBUG") == "1") Sys.stderr().writeString(haxe.CallStack.toString(haxe.CallStack.exceptionStack()) + "\n");
			error = Std.string(e);
		}
		// (the modules' declaration classes, made when looked up: helder.tools.tsc.api.Libraries)
		actx.configMacros.unshift("helder.tools.tsc.api.Libraries.install()");
		if (api != null) for (m in api.modules) {
			var parts = m.split(".");
			actx.classes.push(new core.Globals.GlobalTypePath(parts.slice(0, parts.length - 1), parts[parts.length - 1]));
		}
		return {project: project, api: api, error: error};
	}

	// a class path added to the build (and to its macros' context, once there is one)
	static function classPath(com:context.Common.CommonContext, dir:String) {
		var cp = new core.ClassPath.DirectoryClassPath(core.Path.addTrailingSlash(dir), User);
		com.classPaths.add(cp);
		var mcom = com.getMacros();
		if (mcom != null) mcom.classPaths.add(cp.clone());
		com.classPaths.clearCache();
	}

	// hxmc's generation (hxmc.Main.generate) with the TypeScript program
	// lowered into the IR it is about to compile (its beforeCodegen seam).
	function lower(com:context.Common.CommonContext, entry:String) {
		phase("type (haxe)");
		var ready = prepared;
		prepared = null;
		// (helder dev's watcher: the program's files, beside the modules
		// helder.tools.cli.Deps wrote; a failed check's too, so a fix is seen)
		var deps = core.Define.rawDefinedValueSafe(com.defines, DEFINE + ".deps", "");
		if (deps != "") {
			var listed = sys.FileSystem.exists(deps) ? sys.io.File.getContent(deps) : "";
			sys.io.File.saveContent(deps, listed + [for (f in Project.read) f + "\n"].join(""));
		}
		if (ready == null) throw "TSHX004: the TypeScript program was not prepared";
		if (ready.error != null) throw ready.error;
		if (deps != "") {
			var css = [for (m in ready.project.css.active) {file: m.files[0], files: m.files, names: m.signature}];
			sys.io.File.saveContent(deps + ".css.json", haxe.Json.stringify({root: ready.project.css.root, modules: css}));
		}
		// (the manifest the build's typing made: each module's on its declaration class)
		if (ready.api != null) {
			var parts = [];
			for (t in com.types) switch t {
				case TClassDecl(c):
					var json = hxmc.ir.Lower.metaString(Manifest.META, c.clMeta);
					if (json != null) parts.push({ident: hxmc.ir.Lower.nativeName(c), json: json});
				case _:
			}
			if (parts.length > 0) ready.api.manifest = new Manifest(parts);
			// (the keeps of the classes the program does not name: not lowered)
			var keeps = [for (k in ready.api.keeps) k => true];
			com.types = com.types.filter(t -> switch t {
				case TClassDecl(c) if (core.Meta.has(Custom(Manifest.KEEP), c.clMeta)): keeps.exists(core.Globals.sTypePath(c.clPath));
				case _: true;
			});
		}
		var dev = core.Define.rawDefined(com.defines, "hxmc.dev");
		hxmc.Main.generate(com, com.file, (com, p) -> {
			phase("lower runtime");
			// The keep lets hxmc lower the Haxe installers. ES modules call them in evaluation order.
			if (ready.project.css.active.iterator().hasNext()) for (f in p.inits.copy()) if (f.name == "helder_js_CssModuleKeep__init") {
				p.inits.remove(f);
				p.roots.remove(f);
			}
			// (the literal styles' keeps: their __init__s named what the lowering may call)
			for (f in p.inits.copy()) if (StringTools.startsWith(f.name, "helder_js_TsStyles_")) {
				p.inits.remove(f);
				p.roots.remove(f);
			}
			var frontend = new Lowering(ready.project, p, ready.api, dev, name -> core.Define.rawDefined(com.defines, name) ? core.Define.rawDefinedValueSafe(com.defines, name, "1") : null);
			// (a TSHX004 of a program importing another helder than this one: said so)
			try frontend.lower() catch (e:Dynamic) {
				var m = Std.string(e), why = Mixed.explain(m, Project.read, source());
				if (why == m) throw e;
				throw why;
			}
			// (the build's report of its groups, through the compiler's output: a compilation server's client sees it)
			for (l in frontend.report) compiler.io.CompilerIo.writeOut(com.requestScope.io, l + "\n");
			// (what the program links of helder's API: its package's classes and permissions)
			final own = Roots.roots(source());
			Uses.record(com, [for (f in p.funcs) f.name], [
				for (f in Project.read)
					if (!f.endsWith(".d.ts") && !f.endsWith(".css") && f.indexOf("/node_modules/") < 0 && !Lambda.exists(own, r -> f.startsWith(r))) sys.io.File.getContent(f)
			]);
			// (the manifest's keeps: their __init__s named what the lowering may call, they run no more)
			if (ready.api != null && ready.api.manifest != null) {
				var keeps = [for (k in ready.api.manifest.keep) k + "__init" => true];
				for (f in p.funcs) if (keeps.exists(f.name)) {
					p.inits.remove(f);
					p.roots.remove(f);
				}
			}
			Verifier.check(p);
			phase("lower program");
			if (core.Define.rawDefined(com.defines, DEFINE + ".roundtrip_ir")) {
				var text = TextIR.dump(p);
				TextIR.parse(p, text);
				Verifier.check(p);
				if (TextIR.dump(p) != text) throw "TSHXIR004: text round trip changed IR";
			}
			var dump = core.Define.rawDefinedValueSafe(com.defines, DEFINE + ".dump_ir", "");
			if (dump != "") sys.io.File.saveContent(dump, TextIR.dump(p));
			if (core.Define.rawDefined(com.defines, DEFINE + ".coverage")) {
				Sys.println(haxe.Json.stringify(frontend.coverage()));
				Sys.exit(0);
			}
			// (the engine's features it links, as hxmc's reach keeps them, and the warnings at its Haxe
			// modules' openers: helder.tools.compiler.World, a Haxe program's report)
			final world = helder.tools.compiler.World.of(com, p);
			compiler.io.CompilerIo.writeOut(com.requestScope.io, "helder: linked: " + (world.linked.length == 0 ? "no features" : world.linked.join(", ")) + "\n");
			// (an opener kept: a warning at each of the program's own names that install it, else none)
			if (world.opens)
				for (o in helder.tools.tsc.lower.Features.openers(ready.project, [for (r in Roots.roots(source())) haxe.io.Path.addTrailingSlash(r) + "helder/"]))
					compiler.io.CompilerIo.writeOut(com.requestScope.io, '${o.at} : Warning : ${o.why} links the whole DOM and cascade\n');
			phase("reach (the report's)");
		});
		phase("generate");
	}

	// `<compiler> <entry> ...`: the compiler's short form for a TypeScript program
	public function direct(args:Array<String>):Null<Array<String>> {
		if (args[0] == "--declarations") return Generator.direct(args.slice(1), source());
		if (args[0] == "--content-mapper") {
			Mapper.serve(source());
			Sys.exit(0);
		}
		if (!~/\.(m|c)?[jt]sx?$/.match(args[0])) return null;
		args = args.copy();
		var entry = args.shift(), out = "bin/" + Path.withoutExtension(Path.withoutDirectory(entry)), target:Null<String> = null;
		var defines = ["-D", DEFINE + "=" + FileSystem.fullPath(entry)];
		while (args.length > 0) switch args.shift() {
			case "-o": out = args.shift();
			case "--target": target = args.shift();
			case "--dump-ir": defines = defines.concat(["-D", DEFINE + ".dump_ir=" + args.shift()]);
			case "--roundtrip-ir": defines = defines.concat(["-D", DEFINE + ".roundtrip_ir"]);
			case "--coverage": defines = defines.concat(["-D", DEFINE + ".coverage"]);
			case "-D": defines = defines.concat(["-D", args.shift()]);
			case "--cp": defines = defines.concat(["-cp", args.shift()]);
			case a: throw 'unexpected argument $a (<compiler> <entry.ts> [-o out] [--target t] [-D name[=value]] [--cp dir] [--dump-ir file] [--roundtrip-ir] [--coverage])';
		}
		if (!FileSystem.exists(entry)) throw '$entry: TSHX002: input file not found';
		var result = Roots.cps(source()).concat(["-main", "helder.js.Seed", "--custom-target", "hxmc=" + out]).concat(defines);
		// (markup's braces read as code, as helder's CLI builds: helder.tools.cli.Compiler.markup)
		if (!Lambda.exists(defines, d -> d.startsWith("helder.markup-stock"))) result = result.concat(["-D", "hxmc.markup-braces"]);
		if (target != null) result = result.concat(["-D", "hxmc.target=" + target]);
		// (Linux: the dynamic glibc mode, as helder's CLI builds (Entry.args) and the lanes: the system's
		// libraries (Wayland's, X11's, EGL's, GTK's) are shared ones, and helder.app.os types them for any Linux build)
		// (the target given by --target or by -D hxmc.target=; neither: the host's)
		final given = target ?? Lambda.fold(defines, (d, t) -> StringTools.startsWith(d, "hxmc.target=") ? d.substr(12) : t, null);
		final linux = given != null ? StringTools.startsWith(given, "linux-") : Sys.systemName() == "Linux";
		if (linux && !Lambda.exists(defines, d -> StringTools.startsWith(d, "hxmc.libc"))) result = result.concat(["-D", "hxmc.libc=glibc"]);
		return result;
	}

	// helder's sources (the class path holding helder.js)
	static function source():String
		return Compiler.source("helder/js/Seed.hx");

	static var started = haxe.Timer.stamp();
	static final timings = Sys.getEnv("HELDER_TS_TIMES") == "1";

	// (HELDER_TS_TIMES=1: where a build's time goes)
	static function phase(name:String) {
		// (helder.tools.compiler.Phases: a build's phases, -D helder.phases; typing and codegen are the compiler's)
		switch name {
			case "check (tsgo)": helder.tools.compiler.Phases.mark("check (tsgo)");
			case "lower runtime": helder.tools.compiler.Phases.mark("lowering");
			case "lower program": helder.tools.compiler.Phases.mark("lowering (TypeScript)");
			case _:
		}
		if (!timings) return;
		var now = haxe.Timer.stamp();
		Sys.stderr().writeString(name + ": " + Math.round((now - started) * 1000) + "ms\n");
		started = now;
	}
}
