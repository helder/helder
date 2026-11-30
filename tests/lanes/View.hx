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
		{name: "layout-conformance", about: "flexbox and grid against Taffy's fixtures", run: layoutConformance},
		{name: "ui-soft", about: "helder.ui drawn on the CPU, writing the goldens", run: uiSoft},
		{name: "ui-draw", about: "helder.ui's GPU renderer against golden images", run: uiDraw},
		{name: "ui-web", about: "helder.ui as wasm32-wasi in headless Chromium", run: uiWeb},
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

	static function layoutConformance() {
		interp(cps(["src", "tests/ui", "tests/layout-conformance"]), "LayoutConformanceCheck");
	}

	static function uiPrograms() {
		var t = GFX_TARGET;
		var programs = ["UiDrawCheck", "LayerCheck", "ClipboardCheck", "EmojiCheck", "BoxCheck", "SnapCheck", "WindowCheck", "AsyncScrollCheck", "GlassCheck"];
		if (t.startsWith("macos-")) programs = programs.concat(["SystemLayersWindowCheck", "GlassWindowCheck"]);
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
		var programs = ["UiDrawCheck", "BoxCheck", "EmojiCheck", "SnapCheck", "GlassCheck"];
		// (-D helder.headless: no window code, static on Linux)
		var soft = ["-D", "helder.soft", "-D", "helder.headless", "-D", 'hxmc.target=$HOST'];
		prebuild([for (m in programs) {out: exePath('$b/$m', HOST), args: uiCp().concat(["-main", m]).concat(soft)}]);
		for (m in programs)
			hxmc(exePath('$b/$m', HOST), uiCp().concat(["-main", m]).concat(soft));
		shell('$b/UiDrawCheck tests/ui/draw.png $b/draw.png$bless');
		shell('$b/BoxCheck tests/ui/boxes.png $b/boxes.png');
		shell('$b/EmojiCheck tests/ui/emoji.png $b/emoji.png');
		shell('$b/SnapCheck');
		shell('$b/GlassCheck tests/ui/glass.png $b/glass.png$bless');
		Sys.putEnv("HELDER_FONT_DIRS", "");
	}

	static function uiDraw() {
		uiPrograms();
		var b = 'bin/ui/$GFX_TARGET';
		// (the goldens are the CPU's: ui-soft blesses them)
		var bless = "";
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
		shell('$gpu $b/UiDrawCheck tests/ui/draw.png $b/draw.png$bless');
		shell('LIBGL_ALWAYS_SOFTWARE=1 $xvfb $b/UiDrawCheck tests/ui/draw.png $b/window.png --window');
		shell('$gpu $b/LayerCheck');
		shell('$gpu $b/EmojiCheck tests/ui/emoji.png $b/emoji.png');
		shell('$gpu $b/BoxCheck tests/ui/boxes.png $b/boxes.png');
		shell('$gpu $b/SnapCheck');
		// (Liquid Glass drawn: its backdrop, blur and lens against the CPU's)
		shell('$gpu $b/GlassCheck tests/ui/glass.png $b/glass.png');
		shell('$xvfb $b/WindowCheck');
		// (the compositor's scrolling: its physics and frames against the program's, then in a window the program blocked while scroll input comes)
		shell('$gpu $b/AsyncScrollCheck');
		// (Core Animation's layers: the same scene composited by it and by the textured compositor, window captures compared)
		if (GFX_TARGET.startsWith("macos-") && !linux) shell('$b/SystemLayersWindowCheck');
		// (the system's Liquid Glass, macOS 26: its views in the layer tree, kept in the background)
		if (GFX_TARGET.startsWith("macos-") && !linux) shell('HELDER_BACKGROUND=1 $b/GlassWindowCheck');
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

	static function uiWeb() {
		var b = "bin/ui";
		// (the browser's scroll views driving the scrollers: wheels, clicks, keys and swipes)
		wasm('$b/WebScrollPage.wasm', uiCp().concat(["-main", "WebScrollPage"]));
		run(NODE, ["tests/ui/web-scroll.mjs", '$b/WebScrollPage.wasm']);
		// (Liquid Glass drawn on WebGPU and WebGL2 against the CPU's golden)
		wasm('$b/WebGlass.wasm', uiCp().concat(["-main", "WebGlass"]));
		run(NODE, ["tests/ui/web-glass.mjs", '$b/WebGlass.wasm']);
		// (the browser as the compositor: the window's layers canvases of the page, against the flat window; scrolled while the program is busy)
		wasm('$b/WebLayersPage.wasm', uiCp().concat(["-main", "WebLayersPage"]));
		run(NODE, ["tests/ui/web-layers.mjs", '$b/WebLayersPage.wasm']);
	}
}
