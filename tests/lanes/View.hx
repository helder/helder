package lanes;

import sys.FileSystem;
import sys.io.File;
import lanes.Tools.*;

using StringTools;

class View {
	public static final LANES:Array<Lane> = [
		{name: "view", about: "helder.app.view on Eval, natively and as JavaScript", run: view},
		{name: "view-stores", about: "helder.app.view's graph tests through stores (atoms)", run: viewStores},
		{name: "ui", about: "helder.engine.ui: a style checked when built; World's report", run: () -> {
			styleErrors();
			world();
		}},
		{name: "ui-web", about: "helder.engine.ui as wasm32-wasi in headless Chromium: the browser's scroll views and the text mirror", run: uiWeb},
		{name: "ui-soft", about: "helder.engine.ui drawn on the CPU, writing the goldens", run: uiSoft},
		{name: "ui-draw", about: "helder.engine.ui's GPU renderer against golden images", run: uiDraw},
		{name: "document-window", about: "the HTML Standard in a real window (Page, its own sheets): load to the first frame, scroll, hover, resize, each frame timed with its paint against document.md's budgets, laid out whole between the loop's turns (fetched into bin/bench/html)", run: documentWindow}
	];

	// (a window in the background; Linux: in Xvfb, drawn on the CPU's GL)
	static function documentWindow() {
		run(NODE, ["tests/bench/pages.mjs"]);
		var b = 'bin/ui/$GFX_TARGET/DocumentWindowCheck';
		native(b, cps(["src", "tests/ui"]).concat(["-main", "DocumentWindowCheck"]), GFX_TARGET);
		var pre = Sys.systemName() == "Linux" ? 'LIBGL_ALWAYS_SOFTWARE=1 $XVFB -a -s "-screen 0 1280x1024x24" ' : "HELDER_BACKGROUND=1 ";
		var page = Sys.getEnv("DOCUMENT_PAGE") ?? "html-spec";
		shell('$pre${exePath(b, GFX_TARGET)} bin/bench/html/$page.html bin/bench/html/$page-sheets.json');
	}

	static function view() {
		var cp = cps(["src", "tests/view"]);
		interp(cp, "ViewCheck", [TOOL]);
		exe("bin/view/ViewCheck", cp.concat(["-main", "ViewCheck"]));
		run(exePath("bin/view/ViewCheck", HOST), []);
		js("bin/view/ViewCheck.js", cp.concat(["-main", "ViewCheck"]));
		run(NODE, ["bin/view/ViewCheck.js"]);
	}

	// (tests/view/graph run in a store each test (home), and through a store's
	// nodes of the default's (foreign): tests/view/graph/Stores.hx)
	static function viewStores() {
		for (mode in ["home", "foreign"])
			run(helderCli(), ["test", "tests/view/graph"], ["HELDER_GRAPH_STORES" => mode]);
		// (reactive-framework-test-suite's cases, plain and through stores: tests/view/conformance)
		js("bin/conformance/framework.js", cps(["src", "tests/view/conformance"]).concat(["-main", "Framework"]));
		run(NODE, ["tests/view/conformance/conformance.mjs", "bin/conformance/framework.js"]);
	}

	// (a style's literal and a CSS module checked when the program is built: a misspelt name, a selector no
	// style has, an error of the build at its place)
	static function styleErrors() {
		for (f in [
			{main: "MisspeltField", says: "a style has no field paddin; did you mean padding?"}
		]) {
			var out = 'bin/ui/style-errors/${f.main}';
			var r = build(cps(["src", "tests/ui/fast/errors"]).concat(["-main", f.main, "--custom-target", 'hxmc=$out']).concat(os([])), '$out.log');
			if (r.code == 0) throw new Failed('${f.main}: built, expected to fail');
			if (r.log.indexOf(f.says) < 0) throw new Failed('${f.main}: failed without "${f.says}":\n${r.log}');
			Sys.println('${f.main}: fails as it should (${f.says})');
		}
	}

	// (World's report, typed alone: a <table> links table layout and no cascade; innerHTML of a run-time string
	// warns at its line)
	static function world() {
		for (f in [
			{main: "OneTable", says: ["helder: linked: computed values: relative lengths, table layout\n"], not: ["cascade", "WARNING"]},
			{main: "ModuleMiss", says: ["card.module.css:8: characters 3-8", "custom properties (--gap)"], not: ["box-sizing", "margin-inline", "float"]},
			{main: "RuntimeInner", says: ["RuntimeInner.hx:8: characters 21-30", "innerHTML of a run-time string links the whole DOM and cascade"], not: []}
		]) {
			var out = 'bin/ui/world/${f.main}';
			var r = build(cps(["src", "tests/world"]).concat(["-main", f.main, "-dce", "full", "--custom-target", 'hxmc=$out', "--no-output"]).concat(os([])),
				'$out.log');
			if (r.code != 0) throw new Failed('${f.main}: did not build:\n${r.log}');
			for (s in f.says) if (r.log.indexOf(s) < 0) throw new Failed('${f.main}: no "$s" in its report:\n${r.log}');
			for (s in f.not) if (r.log.indexOf(s) >= 0) throw new Failed('${f.main}: "$s" in its report:\n${r.log}');
			Sys.println('${f.main}: ${f.says.join("; ")}');
		}
		// (built as a user builds them, `helder build`: a hello world with a CSS module's class, in TypeScript and
		// in Haxe, links no opener and warns nowhere; a TypeScript program's innerHTML warns at its own line)
		final quiet = ["WARNING", "cascade", "every tag", "MacroStringTools", "Notifications.hx"];
		for (f in [
			{file: "hello.tsx", says: ["helder: linked: "], not: quiet},
			{file: "Hello.hx", says: ["helder: linked: "], not: quiet},
			{file: "inner.ts", says: ["inner.ts:3: characters 15-24", "innerHTML of a run-time string links the whole DOM and cascade"], not: ["Builtins.hx", "MacroStringTools"]}
		]) {
			var out = 'bin/ui/world/${f.file.replace(".", "-")}';
			var r = build(["build", 'tests/world/${f.file}', "-o", out], '$out.log', helderCli());
			if (r.code != 0) throw new Failed('${f.file}: did not build:\n${r.log}');
			for (s in f.says) if (r.log.indexOf(s) < 0) throw new Failed('${f.file}: no "$s" in its report:\n${r.log}');
			for (s in f.not) if (r.log.indexOf(s) >= 0) throw new Failed('${f.file}: "$s" in its report:\n${r.log}');
			Sys.println('${f.file}: ${f.says.join("; ")}');
		}
	}

	// (the web's own scrolling and text input, end to end: a wheel scrolling a container through the browser's
	// scroll view, keys typed into a field through the page's textarea mirror; one page, one process)
	static function uiWeb() {
		wasm("bin/web/WebPage.wasm", cps(["src", "tests/web"]).concat(["-main", "WebPage"]));
		run(NODE, ["tests/web/web.mjs", "bin/web/WebPage.wasm"]);
	}

	static function uiPrograms() {
		var t = GFX_TARGET;
		var programs = ["ClipboardCheck", "EmojiCheck", "WindowCheck"];
		if (t.startsWith("linux-")) programs = programs.concat(["KeyInputCheck"]);
		for (m in programs)
			native('bin/ui/$t/$m', uiCp().concat(["-main", m]), t);
	}

	// (the image tests drawn on the CPU: their goldens; on Linux static, so nothing of a GPU's can be loaded)
	static function uiSoft() {
		var b = 'bin/ui-soft/$HOST', bless = BLESS ? " --bless" : "";
		// (the goldens' faces on every machine, none of the system's: DejaVu 2.37, as CI's fonts-dejavu-core; a Mac's
		// Helvetica and its own Inter drew them otherwise)
		run(NODE, ["tests/dejavu.mjs"]);
		Sys.putEnv("HELDER_FONT_DIRS", sys.FileSystem.fullPath("bin/fonts/dejavu-2.37"));
		var programs = ["EmojiCheck"];
		// (-D helder.headless: no window code, static on Linux)
		var soft = ["-D", "helder.soft", "-D", "helder.headless", "-D", 'hxmc.target=$HOST'];
		prebuild([for (m in programs) {out: exePath('$b/$m', HOST), args: uiCp().concat(["-main", m]).concat(soft)}]);
		for (m in programs)
			hxmc(exePath('$b/$m', HOST), uiCp().concat(["-main", m]).concat(soft));
		shell('$b/EmojiCheck tests/ui/emoji.png $b/emoji.png');
		Sys.putEnv("HELDER_FONT_DIRS", "");
	}

	static function uiDraw() {
		uiPrograms();
		var b = 'bin/ui/$GFX_TARGET';
		// (the goldens are the CPU's: ui-soft blesses them)
		var gpu = "LIBGL_ALWAYS_SOFTWARE=1 env -u DISPLAY";
		// (Linux: a window in Xvfb; elsewhere the desktop's own)
		var linux = Sys.systemName() == "Linux";
		var xvfb = linux ? '$XVFB -a -s "-screen 0 640x480x24"' : "";
		// (the goldens' faces and raster elsewhere too: DejaVu 2.37 alone, drawn by helder's engine as FreeType draws
		// them on Linux; a Mac's Core Text drew lighter text on dark)
		if (!linux) {
			run(NODE, ["tests/dejavu.mjs"]);
			Sys.putEnv("HELDER_FONT_DIRS", sys.FileSystem.fullPath("bin/fonts/dejavu-2.37"));
			Sys.putEnv("HELDER_TEXT_ENGINE", "helder");
		}
		shell('$gpu $b/EmojiCheck tests/ui/emoji.png $b/emoji.png');
		shell('$xvfb $b/WindowCheck');
		if (!linux) {
			Sys.putEnv("HELDER_FONT_DIRS", "");
			Sys.putEnv("HELDER_TEXT_ENGINE", "");
			return;
		}
		// (the clipboard: Xvfb's own, not a desktop's in use; X11's text input
		// and AT-SPI: Linux's; Windows' are the window lane's)
		shell('$xvfb $b/ClipboardCheck');
		shell('$xvfb $b/KeyInputCheck');
	}
}
