package lanes;

import sys.FileSystem;
import sys.io.File;
import lanes.Tools.*;

using StringTools;

class Os {
	public static final LANES:Array<Lane> = [
		{name: "app", about: "App.run turning helder.core.async's loop", run: app},
		{name: "window", about: "helder.app.os's windows, menus, input methods and accessibility", run: window},
		{name: "wayland", about: "helder.app.os on Wayland under a headless weston", run: wayland},
		{name: "store", about: "macOS: helder.app.os.Purchases in an app bundle", run: store},
		{name: "os", about: "helder.app.os Places and Trash", run: placesTrash},
		{name: "system-images", about: "the system's image and media decoders", run: systemImages},
		{name: "dbus", about: "the D-Bus client against a real dbus-daemon", run: dbus},
		{name: "audio", about: "helder.app.os's audio back ends without speakers", run: audio},
		{name: "audio-web", about: "WebAudio and helder.web.media on the web", run: audioWeb},
		{name: "touch-web", about: "pointers, back and history in headless Chromium", run: touchWeb}
	];

	static function app() {
		native('bin/os/$GFX_TARGET/AppLoopCheck', cps(["src", "tests/os"]).concat(["-main", "AppLoopCheck"]), GFX_TARGET);
		var exe = exePath('bin/os/$GFX_TARGET/AppLoopCheck', GFX_TARGET);
		if (GFX_TARGET.startsWith("linux-")) shell('$XVFB -a ' + exe) else run(exe, []);
		// (its last window closed while a timer repeats: the process exits)
		native('bin/os/$GFX_TARGET/AppQuitCheck', cps(["src", "tests/os"]).concat(["-main", "AppQuitCheck"]), GFX_TARGET);
		var quit = exePath('bin/os/$GFX_TARGET/AppQuitCheck', GFX_TARGET);
		// (killed by an alarm if it hangs: 142; `stay`: the app goes on without windows, reopened, then quit)
		for (mode in ["", "stay"]) {
			var said = "", code = 0;
			if (Sys.systemName() == "Windows") {
				// (no sh or perl there: killed by a watchdog thread)
				var p = new sys.io.Process(quit, mode == "" ? [] : [mode]), done = false;
				sys.thread.Thread.create(() -> {
					var until = Sys.time() + 20;
					while (!done && Sys.time() < until) Sys.sleep(0.1);
					if (!done) p.kill();
				});
				said = p.stdout.readAll().toString();
				code = p.exitCode();
				done = true;
				p.close();
				if (said.indexOf("main returns") < 0 && code != 0) code = 142;
			} else {
				var out = 'bin/os/$GFX_TARGET/AppQuitCheck$mode.txt';
				code = Sys.command("sh", ["-c", (GFX_TARGET.startsWith("linux-") ? '$XVFB -a ' : "") + 'perl -e \'alarm shift; exec @ARGV\' 20 $quit $mode > $out']);
				said = File.getContent(out);
			}
			Sys.print(said);
			if (code == 142) throw new Failed('AppQuitCheck $mode: still running 20 s on');
			var want = mode == "" ? "AppQuitCheck: the loop ended" : "told 2 times, reopened 1, quit true";
			if (code != 0 || said.indexOf(want) < 0) throw new Failed('AppQuitCheck $mode: exit code $code');
			if (mode == "stay" && said.indexOf("without windows for 0 ticks") >= 0) throw new Failed("AppQuitCheck stay: its loop stopped without windows");
		}
	}

	// (the viewer's own tests from its directory, its project: helder test there)
	static function store() {
		if (Sys.systemName() != "Mac") throw new Failed("the store lane: on macOS only");
		var app = "bin/store/StoreCheck.app";
		run(helderCli(), ["build", "tests/store/StoreCheck.hx", "--target", "macos", "-o", app]);
		if (!FileSystem.exists('$app/Contents/Frameworks/HelderStore.dylib')) throw new Failed('$app: no Contents/Frameworks/HelderStore.dylib');
		shell('codesign --verify --deep --strict -v $app');
		var archs = ["arm64"];
		if (Sys.command("sh", ["-c", "arch -x86_64 /usr/bin/true 2> /dev/null"]) == 0) archs.push("x86_64");
		for (a in archs) {
			shell('arch -$a $app/Contents/MacOS/StoreCheck > bin/store/$a.txt');
			var said = File.getContent('bin/store/$a.txt');
			Sys.print(said);
			if (said.indexOf("store: available true") < 0 || said.indexOf("store: ok") < 0) throw new Failed('StoreCheck ($a): $said');
		}
	}

	static function systemImages() {
		native('bin/os/$GFX_TARGET/SystemImagesCheck', cps(["src", "tests/os"]).concat(["-main", "SystemImagesCheck"]), GFX_TARGET);
		var exe = exePath('bin/os/$GFX_TARGET/SystemImagesCheck', GFX_TARGET), args = ["tests/os/images"];
		if (GFX_TARGET.startsWith("macos-")) {
			run("sips", ["-s", "format", "heic", "tests/os/images/gradient-lzw.tif", "--out", "bin/os/gradient.heic"]);
			args.push("bin/os/gradient.heic");
		}
		if (GFX_TARGET.startsWith("windows-") && !HOST.startsWith("windows-")) run("wine", [exe].concat(args)) else run(exe, args);
		// (macOS: helder.web.media's decoders, VideoToolbox's and AudioToolbox's: tests/media/apple/MediaAppleCheck.hx)
		if (GFX_TARGET.startsWith("macos-") && HOST.startsWith("macos-")) {
			native('bin/media/$GFX_TARGET/MediaAppleCheck', cps(["src", "tests/media/apple"]).concat(["-main", "MediaAppleCheck"]), GFX_TARGET);
			run('bin/media/$GFX_TARGET/MediaAppleCheck', ["bin/media"]);
		}
		// (Windows: helder.web.media's decoders, Media Foundation's: tests/media/windows/MediaWindowsCheck.hx)
		if (GFX_TARGET.startsWith("windows-") && HOST.startsWith("windows-")) {
			native('bin/media/$GFX_TARGET/MediaWindowsCheck', cps(["src", "tests/media/windows"]).concat(["-main", "MediaWindowsCheck"]), GFX_TARGET);
			run(exePath('bin/media/$GFX_TARGET/MediaWindowsCheck', GFX_TARGET), []);
		}
		// (Linux: helder.web.media's decoders, libavcodec's and VAAPI's: tests/media/linux/MediaLinuxCheck.hx)
		if (GFX_TARGET.startsWith("linux-") && Sys.systemName() == "Linux") {
			native('bin/media/$GFX_TARGET/MediaLinuxCheck', cps(["src", "tests/media/linux"]).concat(["-main", "MediaLinuxCheck"]), GFX_TARGET);
			run('bin/media/$GFX_TARGET/MediaLinuxCheck', ["bin/media"]);
		}
	}

	// (Linux: a private session bus, dbus-run-session)
	static function dbus() {
		exe("bin/os/DBusCheck", cps(["src", "tests/os"]).concat(["-main", "DBusCheck", "-D", "hxmc.libc=glibc"]));
		run("dbus-run-session", ["--", exePath("bin/os/DBusCheck", HOST)]);
	}

	// (Linux: Xvfb; a Windows target on another host: under Wine)
	// (the protocols the bindings are made from, where the system has their XML)
	static final WAYLAND_XML = [
		"/usr/share/wayland/wayland.xml", "/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml",
		"/usr/share/wayland-protocols/unstable/xdg-decoration/xdg-decoration-unstable-v1.xml", "/usr/share/wayland-protocols/stable/viewporter/viewporter.xml",
		"/usr/share/wayland-protocols/staging/fractional-scale/fractional-scale-v1.xml", "/usr/share/wayland-protocols/staging/cursor-shape/cursor-shape-v1.xml",
		"/usr/share/wayland-protocols/unstable/text-input/text-input-unstable-v3.xml", "/usr/share/wayland-protocols/stable/presentation-time/presentation-time.xml",
		"/usr/share/wayland-protocols/staging/single-pixel-buffer/single-pixel-buffer-v1.xml", "/usr/share/wayland-protocols/stable/linux-dmabuf/linux-dmabuf-v1.xml",
		// (KDE's blur behind a window: plasma-wayland-protocols)
		"/usr/share/plasma-wayland-protocols/blur.xml"
	];

	static function wayland() {
		if ([for (x in WAYLAND_XML) if (!FileSystem.exists(x)) x].length == 0) {
			if (FileSystem.exists("bin/wayland/protocol")) rmrf("bin/wayland/protocol");
			mkdirs("bin/wayland/protocol");
			run(TOOL, MARKUP.concat(cps(["src"])).concat(["--run", "helder.platform.linux.wayland.Scanner", "bin/wayland/protocol"].concat(WAYLAND_XML)));
			for (f in FileSystem.readDirectory("bin/wayland/protocol"))
				if (File.getContent('bin/wayland/protocol/$f') != File.getContent('helder/platform/linux/wayland/protocol/$f'))
					throw new Failed('helder/platform/linux/wayland/protocol/$f differs from what the scanner makes of the system\'s XML (bin/wayland/protocol/$f)');
			Sys.println("wayland: the bindings are the scanner's of the system's XML");
		} else Sys.println("wayland: no wayland-protocols XML here: the bindings not compared");
		if (!GFX_TARGET.startsWith("linux-")) {
			Sys.println("wayland: Linux's alone");
			return;
		}
		native('bin/os/$GFX_TARGET/WaylandCheck', cps(["src", "tests/os"]).concat(["-main", "WaylandCheck"]), GFX_TARGET);
		native('bin/os/$GFX_TARGET/SoftWaylandCheck', cps(["src", "tests/os", "tests/gfx"]).concat(["-main", "SoftWaylandCheck", "-D", "helder.soft"]), GFX_TARGET);
		if (Sys.systemName() != "Linux" || Sys.command("sh", ["-c", "command -v weston > /dev/null"]) != 0) {
			Sys.println("wayland: no weston here: built, not run");
			return;
		}
		shell('sh tests/os/wayland.sh bin/os/$GFX_TARGET/WaylandCheck bin/os "" "" bin/os/$GFX_TARGET/SoftWaylandCheck');
	}

	static function window() {
		native('bin/os/$GFX_TARGET/WindowCheck', cps(["src", "tests/os"]).concat(["-main", "WindowCheck"]), GFX_TARGET);
		var exe = exePath('bin/os/$GFX_TARGET/WindowCheck', GFX_TARGET);
		var wine = GFX_TARGET.startsWith("windows-") && !HOST.startsWith("windows-") ? "wine " : "";
		if (Sys.systemName() == "Linux") shell('$XVFB -a $wine$exe') else run(exe, []);
		native('bin/os/$GFX_TARGET/SettingsCheck', cps(["src", "tests/os"]).concat(["-main", "SettingsCheck"]), GFX_TARGET);
		var settings = exePath('bin/os/$GFX_TARGET/SettingsCheck', GFX_TARGET);
		if (Sys.systemName() == "Linux") shell('$XVFB -a $wine$settings') else run(settings, []);
		// (a window drawn on the CPU, -D helder.soft: its frames shown by
		// helder.app.os.Blit, read back from the window: GfxCheck's window mode;
		// macOS: in a GUI session, the program on the main thread)
		native('bin/os/$GFX_TARGET/GfxTestSoft', gfxCp().concat(["-main", "GfxCheck", "-D", "helder.soft"]), GFX_TARGET);
		var soft = exePath('bin/os/$GFX_TARGET/GfxTestSoft', GFX_TARGET);
		var gui = !GFX_TARGET.startsWith("macos-") || StringTools.trim(output("launchctl", ["managername"], true) ?? "") == "Aqua";
		for (s in ["triangle", "cube"]) {
			var args = ["window", s, 'tests/gfx/$s.png', 'bin/os/soft-$s.png', "5"];
			if (Sys.systemName() == "Linux") shell('$XVFB -a -s "-screen 0 640x480x24" $wine$soft ' + args.join(" "))
			else if (gui) run(soft, args, ["HELDER_THREAD" => "0", "HELDER_BACKGROUND" => "1"])
			else Sys.println("window: not a GUI session: the soft window not run");
		}
		native('bin/os/$GFX_TARGET/LocaleCheck', cps(["src", "tests/os"]).concat(["-main", "LocaleCheck"]), GFX_TARGET);
		var locale = exePath('bin/os/$GFX_TARGET/LocaleCheck', GFX_TARGET);
		if (wine != "") shell('$wine$locale') else run(locale, []);
		// (macOS: HTML's <video> played in a window's document, its frames drawn: tests/media/window/VideoWindow.hx)
		if (GFX_TARGET.startsWith("macos-") && HOST.startsWith("macos-")) {
			native('bin/media/$GFX_TARGET/VideoWindow', cps(["src", "tests/media/window"]).concat(["-main", "VideoWindow"]), GFX_TARGET);
			run('bin/media/$GFX_TARGET/VideoWindow', [], ["HELDER_BACKGROUND" => "1"]);
		}
		// (an inset title bar: tests/os/TitleBarCheck.hx)
		native('bin/os/$GFX_TARGET/TitleBarCheck', cps(["src", "tests/os"]).concat(["-main", "TitleBarCheck"]), GFX_TARGET);
		var bar = exePath('bin/os/$GFX_TARGET/TitleBarCheck', GFX_TARGET);
		if (Sys.systemName() == "Linux") shell('$XVFB -a $wine$bar') else run(bar, []);
		// (the platform's spellchecker: tests/text/SpellCheck.hx)
		native('bin/text/$GFX_TARGET/SpellCheck', cps(["src", "tests/text"]).concat(["-main", "SpellCheck"]), GFX_TARGET);
		var spell = exePath('bin/text/$GFX_TARGET/SpellCheck', GFX_TARGET);
		if (wine != "") shell('$wine$spell bin/text') else run(spell, ["bin/text"]);
		// (Windows' TSF for drawn text fields, the test the input method; again without it: IMM32's)
		if (GFX_TARGET.startsWith("windows-")) {
			native('bin/os/$GFX_TARGET/TsfCheck', cps(["src", "tests/os"]).concat(["-main", "TsfCheck"]), GFX_TARGET);
			var tsf = exePath('bin/os/$GFX_TARGET/TsfCheck', GFX_TARGET);
			if (Sys.systemName() == "Linux") {
				shell('$XVFB -a $wine$tsf');
				shell('HELDER_NO_TSF=1 $XVFB -a $wine$tsf');
			} else {
				run(tsf, []);
				run(tsf, [], ["HELDER_NO_TSF" => "1"]);
			}
		}
		// (a window's HTML in NSAccessibility, in process: tests/ui/MacAccessCheck.hx)
		if (GFX_TARGET.startsWith("macos-") && Sys.systemName() == "Mac") {
			native('bin/ui/$GFX_TARGET/MacAccessCheck', uiCp().concat(["-main", "MacAccessCheck"]), GFX_TARGET);
			run('bin/ui/$GFX_TARGET/MacAccessCheck', [], ["HELDER_BACKGROUND" => "1"]);
		}
	}

	static function placesTrash() {
		var args = osCp().concat(["-main", "PlacesTrashCheck"]);
		var target = Sys.getEnv("OS_TARGET") ?? HOST;
		var out = exePath("bin/os/PlacesTrashCheck", target);
		// (on Linux, link this without glibc or any desktop libraries)
		hxmc(out, args.concat(["-D", 'hxmc.target=$target']));
		run(target.startsWith("windows-") && target != HOST ? "wine" : out,
			target.startsWith("windows-") && target != HOST ? [out] : []);
		if (target == HOST && target.startsWith("linux-")) {
			var desktop = "bin/os/PlacesTrashGlibc";
			native(desktop, args, target);
			run(desktop, []);
		}
		exe("bin/os/PlacesTrashHeadless", args.concat(["-D", "helder.headless"]));
		run(exePath("bin/os/PlacesTrashHeadless", HOST), []);
		var module = "bin/os/PlacesTrashCheck.wasm";
		wasm(module, args);
		wasi(module);
		run(NODE, ["-e", "const m = new WebAssembly.Module(require('fs').readFileSync(process.argv[1])); if (WebAssembly.Module.imports(m).some(i => i.module !== 'wasi_snapshot_preview1')) throw new Error('desktop imports in the web build')", module]);
	}

	static function osCp()
		return cps(["src", "tests/os"]);

	static function audio() {
		for (m in ["AudioOutputCheck", "Tone"])
			native('bin/audio/$AUDIO_TARGET/$m', osCp().concat(["-main", m]), AUDIO_TARGET);
		run("sh", ["tests/os/audio.sh", 'bin/audio/$AUDIO_TARGET']);
	}

	static function audioWeb() {
		wasm("bin/audio/AudioOutputCheck.wasm", osCp().concat(["-main", "AudioOutputCheck"]));
		run(NODE, ["tests/os/web.mjs", "bin/audio/AudioOutputCheck.wasm"]);
		wasm("bin/media/WebSourceCheck.wasm", cps(["src", "tests/media"]).concat(["-main", "WebSourceCheck"]));
		run(NODE, ["tests/media/browser.mjs", "bin/media/WebSourceCheck.wasm"]);
		wasm("bin/media/MediaWebCheck.wasm", cps(["src", "tests/media/web"]).concat(["-main", "MediaWebCheck"]));
		run(NODE, ["tests/media/web/browser.mjs", "bin/media/MediaWebCheck.wasm"]);
	}

	static function touchWeb() {
		wasm("bin/os/PointersWebCheck.wasm", cps(["src", "tests/os"]).concat(["-main", "PointersWebCheck"]));
		run(NODE, ["tests/os/pointers-web.mjs", "bin/os/PointersWebCheck.wasm"]);
		run(NODE, ["tests/os/pointers-web.mjs", "bin/os/PointersWebCheck.wasm", "worker"]);
		wasm("bin/os/BackWebCheck.wasm", cps(["src", "tests/os"]).concat(["-main", "BackWebCheck"]));
		run(NODE, ["tests/os/back-web.mjs", "bin/os/BackWebCheck.wasm"]);
		run(NODE, ["tests/os/back-web.mjs", "bin/os/BackWebCheck.wasm", "worker"]);
	}
}
