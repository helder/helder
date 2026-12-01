package helder.compiler;

import haxe.io.Path;
import sys.FileSystem;

// helder's class paths: its package.json's haxe.classPath beside its src
// (scene too in a checkout; src alone where there is no package.json)
class Roots {
	public static function roots(src:String):Array<String> {
		final pj = Path.join([src, "..", "package.json"]);
		final json:Dynamic = try haxe.Json.parse(sys.io.File.getContent(pj)) catch (_:Dynamic) null;
		final cps:Null<Array<String>> = json?.haxe?.classPath;
		if (cps == null) return [src];
		return [for (c in cps) if (FileSystem.exists(Path.join([src, "..", c]))) FileSystem.fullPath(Path.join([src, "..", c]))];
	}

	// helder's tools beside its src (the compiler, the CLI, the test library)
	public static function tools(src:String):String
		return Path.join([src, "..", "tools"]);

	// (as -cp arguments)
	public static function cps(src:String):Array<String>
		return [for (c in roots(src)) for (a in ["-cp", c]) a];
}
