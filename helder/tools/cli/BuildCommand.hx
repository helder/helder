package helder.tools.cli;

import helder.tools.cli.Style.Tone;
import haxe.io.Path;
import helder.core.async.*;
import sys.FileSystem;

using StringTools;

// `helder build [entry] [--target <t>] [-o <path>]`: a release build (-dce
// full, -D helder.release) into bin/<target>/<name>, its compile time and size printed; for
// web the page and its modules beside the module (bin/web/<name>.html);
// for android an APK (Android: bin/android/<name>.apk), for ios an .ipa
// and for ios-sim an .app (Ios: bin/ios/<name>.ipa, bin/ios-sim/<name>.app);
// for macos a universal app bundle (Mac: bin/macos/<Label>.app; one slice
// with --target macos-arm64 --bundle; windows-* --bundle the .exe as --package
// makes it, its icon and version, unzipped); with
// --package a desktop's release in bin/dist (Desktop: a zip, a .tar.gz).
// `helder run [entry] [-o <path>] [-- args...]`: the same for this machine,
// then run; with --target android or ios on a device (-d, else the one
// there is: Devices.pick), installed and started there, its output here.
// (Their options: Options.) A build of either through a compilation
// server kept warm between them (BuildServer), else the compiler's process.
class BuildCommand {
	@:coroutine public static function run(o:Options, andRun:Bool):Int {
		var e = try Entry.of(o) catch (err:Dynamic) {
			Term.err(Style.usage('helder ${o.command}: $err'));
			return 2;
		}
		if (e.typescript != null) try Compiler.typescript(e.helder) catch (err:Dynamic) {
			Term.err(Style.status("error", Fail, Std.string(err)));
			return 1;
		}
		if (andRun && o.has("headless")) return HeadlessCommand.run(o, e);
		var host = Compiler.hostTarget();
		var mobile = Options.mobile(e.target);
		if (mobile != null) {
			var code = andRun ? runMobile(o, e, mobile) : buildMobile(o, e, mobile);
			return code;
		}
		if (o.has("package")) {
			var t = e.target == "host" ? host : e.target;
			if (andRun || !Desktop.isDesktop(t)) {
				Term.err(Style.usage('helder ${o.command}: --package: helder build --target macos, windows-x86_64 or linux-x86_64 (a desktop release)'));
				return 2;
			}
			Term.out(Style.header("build", [t, "package", e.label()]));
			return Desktop.pack(e, t, o.out);
		}
		if (o.has("bundle") && (e.target == "macos-arm64" || e.target == "macos-x86_64")) {
			if (andRun) {
				Term.err(Style.usage('helder run: --bundle is a build: helder build --target ${e.target} --bundle, then open it'));
				return 2;
			}
			Term.out(Style.header("build", [e.target, "bundle", e.label()]));
			var r = try Mac.build(e, o.out ?? Mac.outFor(e, e.target), Release, null, [e.target]) catch (err:Dynamic) {
				Term.err(Style.status("error", Fail, Std.string(err)));
				return 1;
			}
			return r.ok ? 0 : 1;
		}
		if (o.has("bundle") && e.target.startsWith("windows-")) {
			Term.out(Style.header("build", [e.target, "bundle", e.label()]));
			return Desktop.windowsApp(e, e.target, o.out);
		}
		if (e.target == "macos") {
			if (andRun) {
				Term.err(Style.usage("helder run: --target macos is a bundle: helder build --target macos, then open it"));
				return 2;
			}
			Term.out(Style.header("build", ["macos", e.label()]));
			var r = try Mac.build(e, o.out ?? Mac.out(e), Release) catch (err:Dynamic) {
				Term.err(Style.status("error", Fail, Std.string(err)));
				return 1;
			}
			return r.ok ? 0 : 1;
		}
		if (andRun && e.isWeb()) {
			Term.err(Style.usage("helder run: this machine only (helder dev --target web serves a page; helder build --target web builds one)"));
			return 2;
		}
		if (andRun && e.target != host) {
			Term.err(Style.usage('helder run: ${e.target} is not this machine ($host); helder build --target ${e.target} builds for it'));
			return 2;
		}
		Term.out(Style.header(o.command, [e.target, e.label()]));
		var out = o.out, programArgs = o.programArgs ?? [];
		var exe = out ?? e.out(e.target);
		// (a compilation server kept warm between builds: BuildServer)
		warm = BuildServer.of(e);
		var r = build(e, exe, Release);
		warm = null;
		if (!r.ok) return 1;
		if (e.target == "web") try {
			Manifest.warn(e);
			Page.write(e.helder, exe, e.name, e.manifest == null ? null : {file: e.manifest, cfg: e.config, root: e.root});
		} catch (err:Dynamic) {
			Term.err(Style.status("error", Fail, Std.string(err)));
			return 1;
		}
		if (!andRun) return 0;
		Term.out(Style.status("running", Info, Style.path(exe + (programArgs.length == 0 ? "" : " " + programArgs.join(" ")))));
		var p = new Process(exe.contains("/") || exe.contains("\\") ? exe : './$exe', programArgs);
		p.closeStdin();
		Async.scope(task -> {
			task.async(_ -> Lines.forward(p.stdout, false));
			task.async(_ -> Lines.forward(p.stderr, true));
			null;
		});
		var code = p.wait();
		p.close();
		return code;
	}

	// an APK, an .ipa or an .app (android without a device: a phone's ABI)
	@:coroutine static function buildMobile(o:Options, e:Entry, mobile:String):Int {
		e.target = mobile == "android" ? Android.target(e.target, null) : Ios.target(e.target, "build");
		Term.out(Style.header("build", [e.target, e.main]));
		var r = try {
			if (o.has("bundle") && mobile != "android") throw "--bundle: an Android App Bundle (--target android)";
			if (mobile == "android") Runtime.ensure(e.target);
			if (o.has("bundle")) Android.bundle(e, o.out ?? Android.out(e, true)) else mobile == "android" ? Android.build(e, o.out ?? Android.out(e),
				Release) : Ios.build(e, o.out ?? Ios.out(e), Release);
		} catch (err:Dynamic) {
			Term.err(Style.status("error", Fail, Std.string(err)));
			return 1;
		}
		return r.ok ? 0 : 1;
	}

	// built for the device, installed and started there; its output until it ends
	@:coroutine static function runMobile(o:Options, e:Entry, mobile:String):Int {
		try {
			if (mobile == "android") {
				var d = Android.device(o.device);
				e.target = Android.target(e.target, Android.abi(d.id));
				Term.out(Style.header("run", [e.target, e.main, d.name]));
				Runtime.ensure(e.target);
				var apk = o.out ?? Android.out(e);
				if (!Android.build(e, apk, Release).ok) return 1;
				var id = App.android(e.name, e.config).id;
				Term.spin("installing on " + d.name);
				Android.install(d.id, apk);
				Term.done();
				var log = Android.logcat(d.id);
				Android.start(d.id, id, Android.activity(apk, e.config));
				Term.out(Style.status("running", Info, '$id on ${d.name}' + Style.dim(Style.sep() + "its output: logcat's hxmc")));
				Async.scope(task -> {
					if (log != null) task.async(_ -> Lines.forward(log.stdout, false));
					// (until its process ends: polled; a start that never shows one, 10 s)
					task.async(_ -> {
						var seen = false, t0 = haxe.Timer.stamp();
						while (true) {
							var running = Android.pid(d.id, id) != "";
							if (running) seen = true;
							if (seen && !running || !seen && haxe.Timer.stamp() - t0 > 10) break;
							Async.delay(1);
						}
						// (logcat's last lines first)
						Async.delay(0.5);
						if (log != null) log.stop(1);
					});
					null;
				});
				if (log != null) log.close();
				Term.out(Style.status("closed", Quiet, '$id ended'));
				return 0;
			}
			var d = Ios.device(o.device);
			e.target = Ios.target(e.target, "run");
			Term.out(Style.header("run", [e.target, e.main, d.name]));
			var app = o.out ?? Ios.out(e);
			if (!app.endsWith(".app")) throw '$app: the simulator installs an .app';
			if (!Ios.build(e, app, Release).ok) return 1;
			Term.spin("booting and installing on " + d.name);
			Ios.boot(d);
			Ios.install(d.id, app);
			Term.done();
			var id = Ios.id(e);
			Term.out(Style.status("running", Info, '$id on ${d.name}'));
			return Ios.run(d.id, id, FileSystem.fullPath(Path.directory(app)) + "/run");
		} catch (err:Dynamic) {
			Term.done();
			Term.err(Style.status("error", Fail, Std.string(err)));
			return 1;
		}
	}

	static function sources():Array<String> {
		var dir = Path.removeTrailingSlashes(Sys.getCwd()).split("\\").join("/");
		return ~/[,=]/.match(dir) ? [] : ["-D", 'hxmc.paths=$dir=.,$dir/node_modules/@hxmc/cli/hxmc/bootstrap/hxmc-std=hxmc'];
	}

	// one build by the compiler (a server's when given), its time and size
	// printed; pack (after a build that compiled) makes what the build is
	// for from its output (an APK, a bundle) and names it, a thrown message
	// its failure. The program's assets around it (AssetStep): prepare (iOS)
	// puts the kept ones in the app before it is linked and names them; a
	// build whose built-in files were not those it uses is made again
	@:coroutine public static function build(e:Entry, exe:String, mode:Mode, ?server:Compiler.CompileServer, ?extra:Array<String>,
			?pack:Void->String, ?prepare:Void->Array<String>):{ok:Bool, ms:Int, messages:String} {
		TestCommand.mkdirs(Path.directory(exe));
		var words = e.args().concat(switch mode {
			// (-D helder.release: what only development has left out)
			// (fixups as chains: a table of every pointer less, 160 KB of the browser's; an Intel Mac's oldest macOS may not read them)
			// (its sources named from the project: no one's folders in what ships, and 60 KB less of them in the browser's)
			case Release: ["-dce", "full", "-D", "helder.release"].concat(sources()).concat(e.target == "macos-arm64" ? ["-D", "hxmc.fixup-chains"] : []).concat(AssetStep.define(exe));
			case Dev: ["-D", "hxmc.dev", "-D", "disable-hxb-cache"];
		}).concat(extra ?? []);
		if (!e.isWeb()) {
			var hxmcSrc = Sys.getEnv("HXMC_SRC");
			if (hxmcSrc == null || hxmcSrc == "") hxmcSrc = Compiler.locate("node_modules/@hxmc/source") ?? Compiler.locate("node_modules/helder/node_modules/@hxmc/source");
			if (hxmcSrc != null && FileSystem.exists(hxmcSrc + "/hxmc/src/hxmc/Mir.hx")) {
				words = words.concat(["-cp", hxmcSrc + "/hxmc/src", "-cp", hxmcSrc + "/haxe/src", "-D", "helder.mir_jit"]);
			}
		}
		words = words.concat(["--custom-target", 'hxmc=$exe']);
		var t0 = haxe.Timer.stamp();
		Term.spin("building " + e.name);
		var target = e.isWeb() ? "wasm32-wasi" : e.target, roots = e.classPaths.concat([e.root]);
		var copied = prepare != null ? prepare() : null;
		// (Windows, where hxmc writes in place and a running .exe cannot be
		// written: the last one moved aside, and back when the build fails, the
		// last good build still there to run and serve, helder dev's. Elsewhere
		// hxmc writes the new file beside it and renames it over, the last one
		// left until then: macOS kills a program whose executable is renamed
		// away while it starts, SIGKILL, as an edit right after a reload did)
		var prev = exe + ".prev";
		var moved = false;
		if (Sys.systemName() == "Windows") {
			try FileSystem.deleteFile(prev) catch (_:Dynamic) {}
			if (FileSystem.exists(exe) && !FileSystem.isDirectory(exe) && !FileSystem.exists(prev)) moved = try {
				FileSystem.rename(exe, prev);
				true;
			} catch (_:Dynamic) false;
			if (!moved) try FileSystem.deleteFile(exe) catch (_:Dynamic) {}
		}
		var r = compile(words, server);
		// (the files built in were not those the program uses: a reference
		// added, or one left in dead code only; built again with them)
		if (r.ok && !AssetStep.after(exe, target, roots, mode == Dev, copied)) {
			copied = prepare != null ? prepare() : null;
			r = compile(words, server);
			if (r.ok) AssetStep.after(exe, target, roots, mode == Dev, copied);
		}
		if (moved) {
			if (r.ok && FileSystem.exists(exe)) try FileSystem.deleteFile(prev) catch (_:Dynamic) {}
			else {
				try FileSystem.deleteFile(exe) catch (_:Dynamic) {}
				try FileSystem.rename(prev, exe) catch (_:Dynamic) {}
			}
		}
		if (r.ok && target.startsWith("macos-") && !exe.endsWith(".dylib") && FileSystem.exists(exe)) {
			stampMacSdk(exe, e.name);
		}
		var shown = exe;
		if (r.ok && pack != null) shown = try pack() catch (err:Dynamic) {
			r = {ok: false, messages: Std.string(err)};
			exe;
		}
		var ms = Math.round((haxe.Timer.stamp() - t0) * 1000);
		Term.done();
		if (r.messages != "") Term.write(Diagnostics.format(r.messages), !r.ok);
		if (mode == Release) {
			if (r.ok) Term.out(Style.status("built", Ok, Style.path(shown) + ' in ${Style.time(ms)}' + Style.dim(Style.sep() + size(shown))));
			else Term.err(Style.status("failed", Fail, Style.path(shown) + ' in ${Style.time(ms)}'));
		}
		return {ok: r.ok, ms: ms, messages: r.messages};
	}

	// (helder build's and run's own builds: through the server it keeps warm, else as before)
	static var warm:Null<BuildServer> = null;

	@:coroutine public static function compile(words:Array<String>, server:Null<Compiler.CompileServer>):{ok:Bool, messages:String} {
		var tool = Compiler.tool();
		if (server != null) return server.request(words, Sys.getCwd());
		var w = warm;
		if (w != null) {
			var r = w.build(words, Sys.getCwd());
			if (r != null) {
				if (r.printed != "") Term.write(r.printed);
				return {ok: r.ok, messages: r.messages};
			}
			// (it did not start or answer: this build and the next ones without it)
			warm = null;
		}
		var p = new Process(tool, words);
		p.closeStdin();
		var lines = [];
		Async.scope(task -> {
			task.async(_ -> Lines.collect(p.stdout, lines));
			task.async(_ -> Lines.collect(p.stderr, lines));
			null;
		});
		var code = p.wait();
		p.close();
		return {ok: code == 0, messages: lines.join("\n")};
	}

	// macOS 26.0 SDK in LC_BUILD_VERSION so macOS 26+ renders native Liquid Glass
	// window chrome (traffic lights, corner radii) while keeping minos at 11.0.
	public static inline var MACOS_SDK = 0x1A0000;

	public static function stampMacSdk(exe:String, identifier:String) {
		try {
			var bin = sys.io.File.getBytes(exe);
			var signed = helder.tools.pack.apple.CodeSign.sign(bin, {identifier: identifier, identity: null, sdk: MACOS_SDK});
			var tmp = exe + ".sdk." + Std.random(1 << 30);
			sys.io.File.saveBytes(tmp, signed);
			if (Sys.systemName() != "Windows") Sys.command("chmod", ["+x", tmp]);
			FileSystem.rename(tmp, exe);
		} catch (_:Dynamic) {}
	}

	// a file's size, or a directory's (an .app: its files')
	public static function size(path:String):String {
		var n = bytes(path);
		return n < 1024 * 1024 ? Math.round(n / 1024) + " KB" : Math.round(n / 1024 / 102.4) / 10 + " MB";
	}

	static function bytes(path:String):Float {
		if (!FileSystem.exists(path)) return 0;
		if (!FileSystem.isDirectory(path)) return FileSystem.stat(path).size;
		var n = 0.0;
		for (f in FileSystem.readDirectory(path)) n += bytes('$path/$f');
		return n;
	}
}

enum Mode {
	Release;
	Dev;
}

// a child's output (lines), forwarded or kept
class Lines {
	@:coroutine public static function forward(s:Stream.Source, err:Bool, ?prefix:String) {
		var r = new Reader(s), line;
		while ((line = r.readLine()) != null) {
			if (prefix != null) line = prefix + line;
			if (err) Term.err(line) else Term.out(line);
		}
	}

	@:coroutine public static function collect(s:Stream.Source, into:Array<String>) {
		var r = new Reader(s), line;
		while ((line = r.readLine()) != null) into.push(line);
	}
}
