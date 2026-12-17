package helder.js;

import haxe.io.Path;

// A ModuleHost over the file system, for the command line and test262 (not the browser, whose loader is
// its own): a specifier that starts with "/", "./" or "../" is a path against the importing module's
// directory; any other is an error, as a bare name has no package resolution here.
class ModuleFiles {
	public static function host():ModuleRt.ModuleHost {
		return {
			resolve: (spec, referrer) -> {
				if (StringTools.startsWith(spec, "/")) return Path.normalize(spec);
				if (StringTools.startsWith(spec, "./") || StringTools.startsWith(spec, "../")) {
					var dir = referrer == null ? Sys.getCwd() : Path.directory(referrer);
					return Path.normalize(Path.join([dir, spec]));
				}
				Rt.throwError("TypeError", "Cannot resolve module specifier '" + spec + "': not a path");
				return null;
			},
			fetch: url -> sys.FileSystem.exists(url) && !sys.FileSystem.isDirectory(url) ? sys.io.File.getContent(url) : null,
		};
	}
}
