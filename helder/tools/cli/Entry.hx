package helder.tools.cli;

import helder.tools.compiler.Roots;
import helder.core.compiler.Os;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// What `helder build`, `run` and `dev` build: the entry (their one
// positional, never a target: Options) for a target (--target).
//
//   (nothing)                the working directory, a project
//   app                      a project (package.json, src/Main.hx), else a
//                            directory with one main file (or the one
//                            named as the directory: cube/Cube.hx); a
//                            helder.json's entry first (an app's own
//                            repository: src/LittleSkies.hx)
//   app/Counter.hx           a file: its module is the main class, its
//                            class path the directory its package line
//                            makes it (one up per package segment)
//   app/main.tsx             a TypeScript program (.ts, .tsx): built by
//                            helder's compiler (helder.js) from that file and
//                            what it imports; a project's is src/main.ts(x),
//                            a directory's its main.ts(x)
//
// The nearest package.json at or above the entry adds its class paths
// ("haxe": {"classPath"}, this checkout's src/), its dependencies' (a
// package in node_modules with a "haxe" field: node_modules/helder), and
// the overrides: a "helder" key ({"main", "name", "defines": {k: v}}; an
// app's "id", "label", "version", "versionName", "android" and "ios": App)
// and a helder.hxml beside it, given to every build. Outputs go to the
// project's bin/<target>/<name>.
class Entry {
	// "web" or an hxmc target (host resolved)
	public var target:String;
	// -d/--device: which phone, emulator or simulator (android, ios), null for none
	public var device(default, null):Null<String> = null;
	public var main(default, null):String;
	public var name(default, null):String;
	// the project's directory (bin/ is under it); the class paths, the entry's own first
	public var root(default, null):String;
	public var classPaths(default, null):Array<String> = [];
	// helder's src/ (helder.tools.dev, the browser modules)
	public var helder(default, null):String;
	public var defines(default, null):Array<String> = [];
	public var hxml(default, null):Null<String> = null;
	// the directories watched (the class paths but helder's own when it is a package)
	public var sources(default, null):Array<String> = [];
	// a TypeScript program's entry file (full path), else null
	public var typescript(default, null):Null<String> = null;
	// package.json's "helder" key (null: none): an app's id, label,
	// versions, its "android" and "ios" options (App)
	public var config(default, null):Dynamic = null;
	// the app's manifest (helder.webmanifest at the root: config is its,
	// Manifest), null: none; deprecated: config is package.json's
	// "helder" key's identity instead
	public var manifest(default, null):Null<String> = null;
	public var deprecated(default, null) = false;

	function new() {}

	// the entry (null: .) for a target (null: host); an error's message thrown
	public static function resolve(path:Null<String>, ?target:String, ?device:String):Entry {
		var e = new Entry();
		e.target = target ?? "host";
		e.device = device;
		if (e.target == "host") e.target = Compiler.hostTarget();
		path = clean(path ?? ".");
		if (!FileSystem.exists(path)) throw '$path: no such file or directory';
		if (FileSystem.isDirectory(path) && FileSystem.exists('$path/${HelderJson.FILE}')) {
			// (a directory's helder.json naming its entry: that file, the
			// directory its project's root; a project's (package.json beside
			// it, helder as a dependency: an app of its own) named as the package)
			var named = HelderJson.entry(File.getContent('$path/${HelderJson.FILE}'));
			if (named != null) {
				var f = path == "." ? named : '$path/$named';
				if (!FileSystem.exists(f)) throw '$path/${HelderJson.FILE}: entry: $named: no such file';
				if (isTypescript(f)) e.typescriptFile(f) else e.file(f);
				if (FileSystem.exists('$path/package.json')) e.name = packageName('$path/package.json') ?? e.name;
				return e;
			}
		}
		if (FileSystem.isDirectory(path)) {
			var ts = typescriptMain(path);
			if (ts != null) e.typescriptFile(ts) else if (FileSystem.exists('$path/package.json')) e.project(path) else e.file(mainOf(path));
		} else if (path.endsWith(".hx")) e.file(path) else if (isTypescript(path)) e.typescriptFile(path) else throw '$path: not a .hx, .ts or .tsx file, or a directory';
		return e;
	}

	// whether a root joins this build, by its library.json: a platform's
	// for its targets only, one with "when" only when the program names one
	// of those (scene's: helder.scene...); a root without one always
	function joins(cp:String, t:String):Bool {
		var m:Dynamic = try haxe.Json.parse(File.getContent('$cp/library.json')) catch (_:Dynamic) null;
		if (m == null) return true;
		var targets:Null<Array<String>> = m.targets, when:Null<Array<String>> = m.when;
		if (targets != null && !Lambda.exists(targets, p -> t.startsWith(p))) return false;
		return when == null || Lambda.exists(when, w -> named().contains(w));
	}

	// (the program's own files' text, helder's roots left out: what "when" looks for)
	var text:Null<String> = null;
	function named():String {
		if (text != null) return text;
		var own = [for (c in Roots.roots(helder)) FileSystem.fullPath(c)], b = new StringBuf();
		function walk(d:String)
			for (n in (try FileSystem.readDirectory(d) catch (_:Dynamic) [])) {
				var p = '$d/$n';
				if (n.startsWith(".") || n == "bin" || n == "node_modules" || own.contains(FileSystem.fullPath(p))) continue;
				if (FileSystem.isDirectory(p)) walk(p) else if (~/\.(hx|tsx?|mts)$/.match(n)) b.add(File.getContent(p));
			}
		for (c in classPaths) if (!own.contains(FileSystem.fullPath(c))) walk(c);
		if (typescript != null) b.add(File.getContent(typescript));
		return text = b.toString();
	}

	// (a package.json's app name: its "helder": {"name"}, else its name, its scope left out)
	static function packageName(pj:String):Null<String> {
		var json:Dynamic = try haxe.Json.parse(File.getContent(pj)) catch (_:Dynamic) null;
		var n:Null<String> = json?.helder?.name ?? json?.name;
		return n == null ? null : Path.withoutDirectory(n);
	}

	// (from Options: the entry and the target)
	public static function of(o:Options):Entry
		return resolve(o.entry, o.target, o.device);

// a directory's main file: the only one with a main, else the one named as the directory
	static function mainOf(dir:String):String {
		var files = [for (f in FileSystem.readDirectory(dir)) if (f.endsWith(".hx") && ~/static\s+function\s+main\s*\(/.match(File.getContent('$dir/$f'))) f];
		files.sort(Reflect.compare);
		if (files.length == 1) return '$dir/${files[0]}';
		var named = Path.withoutDirectory(FileSystem.fullPath(dir)).replace("-", "").toLowerCase();
		for (f in files) if (f.substr(0, f.length - 3).toLowerCase() == named) return '$dir/$f';
		throw files.length == 0 ? '$dir: no package.json, and no .hx file with a main' : '$dir: several main files (${files.join(", ")}): name one';
	}

	static function isTypescript(path:String):Bool
		return ~/\.(m|c)?tsx?$/.match(path) && !path.endsWith(".d.ts");

	// a directory's TypeScript program: its src/main.ts(x) when it is a
	// project without src/Main.hx, else its own main.ts(x)
	static function typescriptMain(dir:String):Null<String> {
		var project = FileSystem.exists('$dir/package.json');
		var candidates = project && !FileSystem.exists('$dir/src/Main.hx') ? ['$dir/src/main.ts', '$dir/src/main.tsx'] : ['$dir/main.ts', '$dir/main.tsx'];
		for (f in candidates) if (FileSystem.exists(f)) return f;
		return null;
	}

	// a TypeScript program: the JavaScript runtime's main, the program given as a define
	function typescriptFile(path:String) {
		typescript = FileSystem.fullPath(path);
		var dir = Path.directory(path);
		if (dir == "") dir = ".";
		main = "helder.js.Seed";
		var base = Path.withoutExtension(Path.withoutDirectory(path));
		name = base == "main" ? Path.withoutDirectory(FileSystem.fullPath(dir == "src" || dir.endsWith("/src") ? parent(dir) : dir)) : base;
		var pj = above(dir);
		root = pj == null ? "." : Path.directory(pj);
		if (root == "") root = ".";
		if (pj != null) configure(pj, false);
		root = settingsRoot(dir, root);
		defines = defines.concat(["-D", 'helder.typescript=$typescript']);
		finish();
		sources.unshift(dir);
	}

	function file(path:String) {
		var dir = Path.directory(path);
		if (dir == "") dir = ".";
		var declared = ~/^\s*package\s+([\w.]*)\s*;/m;
		var pack = declared.match(File.getContent(path)) ? declared.matched(1) : "";
		var cp = dir;
		if (pack != "") for (_ in pack.split(".")) cp = parent(cp);
		var module = Path.withoutExtension(Path.withoutDirectory(path));
		main = pack == "" ? module : '$pack.$module';
		name = module;
		classPaths.push(cp);
		var pj = above(dir);
		root = pj == null ? "." : Path.directory(pj);
		if (root == "") root = ".";
		if (pj != null) configure(pj, false);
		root = settingsRoot(dir, root);
		finish();
	}

	// (a helder.json from the entry's directory up to the package's root:
	// its directory the project's, where its files and bin/ are; an example's
	// in this checkout)
	static function settingsRoot(dir:String, root:String):String {
		var d = dir, top = FileSystem.fullPath(root);
		for (_ in 0...32) {
			if (FileSystem.exists('$d/${HelderJson.FILE}')) return d;
			if (FileSystem.fullPath(d) == top) break;
			d = parent(d);
		}
		return root;
	}

	function project(dir:String) {
		root = dir;
		configure('$dir/package.json', true);
		if (main == null) main = "Main";
		var file = classPaths[0] + "/" + main.split(".").join("/") + ".hx";
		if (!FileSystem.exists(file)) throw '$dir: no $file (a project\'s entry point, or package.json\'s "helder": {"main"})';
		finish();
	}

	// package.json's class paths, dependencies and overrides
	function configure(pj:String, own:Bool) {
		var dir = Path.directory(pj);
		if (dir == "") dir = ".";
		var json:Dynamic = try haxe.Json.parse(File.getContent(pj)) catch (e:Dynamic) throw '$pj: $e';
		var cps = paths(json.haxe?.classPath);
		if (own && cps.length == 0) cps = ["src"];
		for (c in cps) add(join(dir, c));
		for (field in ["dependencies", "devDependencies", "peerDependencies"]) {
			var deps:Dynamic = Reflect.field(json, field);
			if (deps != null) for (d in Reflect.fields(deps)) dependency(dir, d);
		}
		var h:Dynamic = json.helder;
		if (h != null) {
			config = h;
			// (a project's main and name: a file in it is its own main, named as it)
			if (own && h.main != null) main = h.main;
			if (own && h.name != null) name = h.name;
			if (h.defines != null) for (k in Reflect.fields(h.defines)) defines = defines.concat(["-D", '$k=${Reflect.field(h.defines, k)}']);
		}
		if (own) name ??= Path.withoutDirectory(Std.string(json.name ?? Path.withoutDirectory(FileSystem.fullPath(dir))));
		if (FileSystem.exists('$dir/helder.hxml')) hxml = '$dir/helder.hxml';
	}

	// a package in node_modules (here or above) with a "haxe" field
	function dependency(dir:String, name:String) {
		var d = FileSystem.fullPath(dir);
		while (true) {
			var pj = '$d/node_modules/$name/package.json';
			if (FileSystem.exists(pj)) {
				var json:Dynamic = try haxe.Json.parse(File.getContent(pj)) catch (_:Dynamic) null;
				if (json?.haxe != null) for (c in paths(json.haxe.classPath)) add(join(Path.directory(pj), c));
				return;
			}
			var up = Path.directory(d);
			if (up == d || up == "") return;
			d = up;
		}
	}

	function finish() {
		manifest = Manifest.find(root);
		if (manifest != null) config = Manifest.load(manifest) else deprecated = Manifest.legacy(config);
		helder = Lambda.find(classPaths, c -> FileSystem.exists('$c/helder/app/dev/Hot.hx'));
		if (helder == null) {
			// (the CLI's own checkout: bin/cli/helder; else HELDER_SRC, helder's
			// own directory or a root of it, as a program built from it says)
			var env = Sys.getEnv("HELDER_SRC");
			var found = Roots.find(Path.directory(Sys.programPath()) + "/../..", "helder/app/dev/Hot.hx")
				?? (env == null || env == "" ? null : Roots.find(Roots.home(env) ?? env, "helder/app/dev/Hot.hx"));
			if (found == null) throw "no helder library: add helder to package.json's dependencies";
			helder = found;
			for (c in Roots.roots(helder)) add(c);
		}
		// (helder's own sources only while they are this project's: this checkout)
		var isLib = helder.contains("node_modules");
		sources = [for (c in classPaths) if (!(isLib && c == helder) && !c.contains("node_modules")) c];
	}

	function add(cp:String) {
		cp = clean(cp);
		if (!classPaths.contains(cp)) classPaths.push(cp);
	}

	// what the header names: the main class, a TypeScript program's file
	public function label():String
		return typescript != null ? Path.withoutDirectory(typescript) : main;

	public function isWeb():Bool
		return target == "web" || target == "wasm32-wasi";

	// the output: <root>/bin/<dir>/<name>, its extension the target's
	public function out(dir:String):String {
		var ext = isWeb() ? ".wasm" : target.startsWith("windows-") ? ".exe" : "";
		return clean('$root/bin/$dir/$name$ext');
	}

	// the compiler's arguments for this entry (the output's and the mode's added by the caller)
	public function args():Array<String> {
		var out = [];
		var t = target == "web" ? "wasm32-wasi" : target;
		for (c in classPaths) if (joins(c, t)) out = out.concat(["-cp", c]);
		out = out.concat(["-main", main, "-D", 'hxmc.target=$t']).concat(Os.define(t));
		if (target.startsWith("linux-")) out = out.concat(["-D", "hxmc.libc=glibc"]);
		// (legacy exception handling: every browser with WebGPU has it, those with WebGL2 since 2021)
		if (target == "web") out = out.concat(["-D", "hxmc.wasm-eh=legacy"]);
		out = out.concat(defines).concat(Compiler.markup(defines));
		// (assets named by path: found under the class paths, else the project)
		out = out.concat(["-D", "helder.root=" + FileSystem.fullPath(root).split("\\").join("/")]);
		if (hxml != null) out.push(hxml);
		return out;
	}

	static function paths(v:Dynamic):Array<String>
		return v == null ? [] : v is String ? [v] : [for (x in (v : Array<Dynamic>)) Std.string(x)];

	// the nearest package.json at or above dir
	static function above(dir:String):Null<String> {
		var d = dir;
		for (_ in 0...64) {
			if (FileSystem.exists('$d/package.json')) return '$d/package.json';
			var full = FileSystem.fullPath(d), up = Path.directory(full);
			if (up == full || up == "") return null;
			d = parent(d);
		}
		return null;
	}

	static function parent(dir:String):String {
		if (dir == "." || dir == "") return "..";
		if (dir == ".." || dir.endsWith("/..")) return '$dir/..';
		var p = Path.directory(dir);
		return p == "" ? "." : p;
	}

	static function join(dir:String, p:String):String
		return Path.isAbsolute(p) ? p : dir == "." ? p : '$dir/$p';

	public static function clean(p:String):String {
		p = Path.normalize(p.split("\\").join("/"));
		while (p.startsWith("./")) p = p.substr(2);
		return p == "" ? "." : p;
	}
}
