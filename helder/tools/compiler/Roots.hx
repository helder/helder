package helder.tools.compiler;

import haxe.io.Path;
import sys.FileSystem;

// helder's class paths: its package.json's haxe.classPath (its checkout's
// directory: every library in helder/<library>, each platform's in
// helder/platform/<target>), found from any of them; the root given alone
// where there is no package.json
class Roots {
	// helder's own directory (its package.json's), from a root of it
	public static function home(root:String):Null<String> {
		// (by the path's text, not the file system's: WASI's has no absolute paths to give)
		var d = Path.normalize(root);
		for (_ in 0...4) {
			if (classPath(Path.join([d == "" ? "." : d, "package.json"])) != null) return d == "" ? "." : d;
			d = Path.normalize(Path.join([d == "" ? "." : d, ".."]));
		}
		return null;
	}

	public static function roots(root:String):Array<String> {
		var h = home(root);
		if (h == null) return [root];
		return [for (c in classPath(Path.join([h, "package.json"])) ?? []) if (FileSystem.exists(join(h, c))) FileSystem.fullPath(join(h, c))];
	}

	// the root of home's (its own package.json's) holding marker, a file under it
	public static function find(home:String, marker:String):Null<String> {
		final cps = classPath(Path.join([home, "package.json"]));
		if (cps == null) return null;
		for (c in cps) if (FileSystem.exists(Path.join([home, c, marker]))) return FileSystem.fullPath(join(home, c));
		return null;
	}

	// helder's libraries: each folder under helder/ with a library.json (helder/app, helder/platform/apple...)
	public static function libraries(root:String):Array<String> {
		var out = [];
		for (r in roots(root)) {
			function walk(d:String, depth:Int)
				for (n in (try FileSystem.readDirectory(d) catch (_:Dynamic) [])) {
					var p = '$d/$n';
					if (!FileSystem.isDirectory(p)) continue;
					if (FileSystem.exists('$p/library.json')) out.push(FileSystem.fullPath(p)) else if (depth < 1) walk(p, depth + 1);
				}
			walk('$r/helder', 0);
		}
		out.sort(Reflect.compare);
		return out;
	}

	// the class path root holding helder's tools (helder/tools: the compiler, the CLI, the test library)
	public static function tools(root:String):String
		return home(root) ?? Path.join([root, ".."]);

	// a package's directories, one per root that has it (helder/<name>)
	public static function dirs(root:String, name:String):Array<String>
		return [for (r in roots(root)) if (FileSystem.isDirectory('$r/helder/$name')) '$r/helder/$name'];

	// (as -cp arguments)
	public static function cps(root:String):Array<String>
		return [for (c in roots(root)) for (a in ["-cp", c]) a];

	// (Path.join's "." and "." is "", which no file system call takes)
	static function join(a:String, b:String):String {
		final p = Path.join([a, b]);
		return p == "" ? "." : p;
	}

	static function classPath(pj:String):Null<Array<String>> {
		var json:Dynamic = try haxe.Json.parse(sys.io.File.getContent(pj)) catch (_:Dynamic) null;
		return json?.haxe?.classPath;
	}
}
