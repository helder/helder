package helder.tools.tsc;

using StringTools;

// A program whose helder/* modules are another helder's than the
// compiler's (a project's tsconfig.json paths to an older checkout): its
// declarations are not the ones the compiler lowers, so what it names of
// helder is "not in the program" (TSHX004). The other helder's source
// directory, or null.
class Mixed {
	public static function of(files:Array<String>, src:String):Null<String> {
		// (the compiler's own: each of its roots)
		var own = [for (r in helder.tools.compiler.Roots.roots(src)) haxe.io.Path.normalize(r.replace("\\", "/"))];
		var module = ~/^(.*)\/helder\/([a-z0-9_]+)(\/[a-z0-9_]+)*\/index\.(d\.)?ts$/;
		for (f in files) {
			var p = real(haxe.io.Path.normalize(f.replace("\\", "/")));
			if (Lambda.exists(own, r -> p.startsWith(r + "/")) || !module.match(p)) continue;
			if (Lambda.exists(own, r -> sys.FileSystem.exists('$r/helder/${module.matched(2)}'))) return module.matched(1);
		}
		return null;
	}

	// (a path as the roots are, symbolic links resolved (Roots.roots' fullPath: macOS's /var is /private/var):
	// its nearest existing directory's real path, the rest as written)
	static function real(p:String):String {
		var dir = p, rest = "";
		while (dir != "" && dir != "/" && !sys.FileSystem.exists(dir)) {
			rest = "/" + haxe.io.Path.withoutDirectory(dir) + rest;
			dir = haxe.io.Path.directory(dir);
		}
		return dir == "" || dir == "/" ? p : haxe.io.Path.normalize(sys.FileSystem.fullPath(dir).replace("\\", "/")) + rest;
	}

	// a TSHX004's message with its cause, when that is it
	public static function explain(message:String, files:Array<String>, src:String):String {
		if (message.indexOf("TSHX004") < 0) return message;
		var other = of(files, src);
		return other == null ? message : message
			+ '\nTSHX004: two helder sources mixed: the program imports helder from $other/helder (a tsconfig.json\'s paths?), the compiler is $src/helder';
	}
}
