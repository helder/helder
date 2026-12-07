package lanes;

import sys.FileSystem;
import sys.io.File;
import lanes.Tools.*;

using StringTools;

private typedef Program = {
	var name:String;
	var dir:String;
	var ?src:String;
	var main:String;
	// (its build's defines, as its project gives them)
	var ?defines:Array<String>;
}

class Size {
	public static var laneArgs:Array<String> = [];

	static final UNUSED = ["helder_engine_ui_flow_TableFlow", "helder_engine_ui_flow_GridFlow", "helder_engine_css_CssCounters_", "helder_engine_css_CssCounterStyles", "helder_core_css_Tokenizer",
		"helder_core_css_Parser", "helder_engine_css_SelectorParser", "helder_engine_dom_Tokenizer", "helder_engine_dom_TreeBuilder", "helder_engine_dom_XmlParser", "helder_engine_ui_box_PagedView",
		"helder_engine_css_CssStyles_", "helder_engine_ui_box_CssBoxStyle", "helder_engine_css_CssComputed_", "helder_engine_css_CssCanonical_"];

	public static final LANES:Array<Lane> = [
		{name: "size", about: "release binary sizes against their baselines (CI; size <program> builds just that program, size apps the browser and headless)", run: check}
	];

	static function check() {
		if (!HOST.startsWith("macos-") && !HOST.startsWith("linux-"))
			throw new Failed("size needs Mach-O or ELF symbols (Windows PE/COFF is unsupported)");
		if (laneArgs.length == 1 && laneArgs[0] == "apps") return run(NODE, ["tests/size/apps.mjs", HOST]);
		var programs:Array<Program> = haxe.Json.parse(File.getContent("tests/size/programs.json"));
		if (laneArgs.length == 1) {
			var name = laneArgs[0];
			var program = Lambda.find(programs, p -> p.name == name);
			if (program != null) programs = [program];
			else throw new Failed('unknown size program $name (choose ${[for (p in programs) p.name].join(", ")}, apps)');
		} else if (laneArgs.length > 1) throw new Failed("usage: bun run test size [program]");

		for (p in programs) {
			// (a TypeScript program: helder's compiler's short form, its entry the main)
			if (~/\.(m|c)?[jt]sx?$/.match(p.main)) {
				var compiler = StringTools.trim(output(NODE, ["helder/tools/compiler/build.mjs", "--quiet"]));
				var args = ['${p.dir}/${p.main}', "-D", "helder.release", "-D", "hxmc.symbols", "-D", "helder.root=" + FileSystem.fullPath(p.dir)];
				for (d in p.defines ?? []) args = args.concat(["-D", d]);
				run(compiler, args.concat(["-o", exePath('bin/size/${p.name}', HOST)]).concat(targetArgs(HOST)));
				run(compiler, args.concat(["-o", 'bin/size/${p.name}.wasm']).concat(targetArgs("wasm32-wasi")));
				continue;
			}
			var cp = p.src == null ? p.dir : '${p.dir}/${p.src}';
			var args = cps(["src", cp]).concat(["-main", p.main, "-dce", "full", "-D", "helder.release", "-D", "hxmc.symbols",
				"-D", "helder.root=" + FileSystem.fullPath(p.dir)]);
			for (d in p.defines ?? []) args = args.concat(["-D", d]);
			var out = 'bin/size/${p.name}';
			native(out, args, HOST);
			wasm('$out.wasm', args);
		}
		// (a plain-div counter links by use alone: no table or grid layout, counters or markers, no parser, no cascade, no
		// value computed when it runs: its sheets' selectors matched by helder.engine.css's matcher, their values computed when built)
		for (name in ["counter", "ts-counter"]) if (Lambda.exists(programs, p -> p.name == name)) {
			var symbols = output("nm", [exePath('bin/size/$name', HOST)]);
			var linked = [for (s in UNUSED) if (symbols.indexOf(s) >= 0) s];
			if (linked.length > 0) throw new Failed('bin/size/$name links what it never uses: ${linked.join(", ")}');
			Sys.println('$name: no table or grid layout, counters, parsers, cascade or value computing linked');
		}
		run(NODE, ["tests/size/report.mjs", HOST].concat(laneArgs));
	}
}
