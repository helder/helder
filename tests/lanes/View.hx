package lanes;

import sys.FileSystem;
import sys.io.File;
import lanes.Tools.*;

using StringTools;

class View {
	public static final LANES:Array<Lane> = [
		{name: "view", about: "helder.view on Eval, natively and as JavaScript", run: view},
		{name: "view-stores", about: "helder.view's graph tests through stores (atoms)", run: viewStores},
		{name: "ui", about: "helder.ui: a style's literal and a CSS module (StyleModule) checked when built", run: styleErrors},
		{name: "ui-soft", about: "helder.ui drawn on the CPU, writing the goldens", run: uiSoft},
		{name: "ui-draw", about: "helder.ui's GPU renderer against golden images", run: uiDraw},
		{name: "document-window", about: "long documents in a real window (DocumentNode: the HTML Standard, the ECMAScript spec, Wikipedia's longest page and Japanese pitch accent, War and Peace, WebKit's chapter-reflow): the wheel, jumps, anchors, the thumb and text dragged, each step's frame in a budget, the live heap flat (fetched into bin/bench/html)", run: documentWindow}
	];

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
			{main: "MisspeltField", says: "a style has no field paddin; did you mean padding?"},
			{main: "MisspeltClass", says: "has no field cardd"},
			{main: "Descendant", says: "descendant.module.css:2: characters 7-8"}
		]) {
			var out = 'bin/ui/style-errors/${f.main}';
			var r = build(cps(["src", "tests/ui/fast/errors"]).concat(["-main", f.main, "--custom-target", 'hxmc=$out']).concat(os([])), '$out.log');
			if (r.code == 0) throw new Failed('${f.main}: built, expected to fail');
			if (r.log.indexOf(f.says) < 0) throw new Failed('${f.main}: failed without "${f.says}":\n${r.log}');
			Sys.println('${f.main}: fails as it should (${f.says})');
		}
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

	// (a window in the background; HELDER_TEST_INPUT=1 adds --real: the drags posted to its own queue at a mouse's pace)
	static function documentWindow() {
		run(NODE, ["tests/bench/pages.mjs"]);
		var b = 'bin/ui/$GFX_TARGET/DocumentWindowCheck';
		native(b, cps(["src", "tests/ui"]).concat(["-main", "DocumentWindowCheck"]), GFX_TARGET);
		var linux = Sys.systemName() == "Linux";
		var pre = linux ? 'LIBGL_ALWAYS_SOFTWARE=1 $XVFB -a -s "-screen 0 1280x1024x24" ' : "HELDER_BACKGROUND=1 ";
		var pages = ["html-spec", "telemann", "ecma262", "war-and-peace", "chapter-reflow", "pitch-accent"];
		for (p in pages)
			shell('$pre${exePath(b, GFX_TARGET)} bin/bench/html/$p.html bin/bench/html/$p-sheets.json');
		// (--front: shown over the other windows, not made key, as a window in use presents; HELDER_TEST_FRONT=1)
		if (Sys.getEnv("HELDER_TEST_INPUT") == "1") for (p in pages)
			shell('${pre}THUMB_HZ=250 THUMB_S=20 ${exePath(b, GFX_TARGET)} bin/bench/html/$p.html bin/bench/html/$p-sheets.json --real${Sys.getEnv("HELDER_TEST_FRONT") == "1" ? " --front" : ""}');
	}
}
