import helder.js.Seed;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;

// The bundle corpus's check (corpus.mjs runs it): each root compiled, a
// module's graph loaded and linked (not run) through its import map, every
// file from the cache. A line a root: `ok`, `fail <why>`; a file not cached
// yet is `need <url>`, which corpus.mjs fetches before running this again.
// Corpus <list.json>: {cache: {url: file}, importmaps: {name: map}, roots: [{url, kind, importmap}]}
class Corpus {
	static function main() {
		Seed.libInit();
		Seed.libInstallAll();
		Eval.install();
		Modules.install();
		var list:Dynamic = haxe.Json.parse(sys.io.File.getContent(Sys.args()[0]));
		var cache:haxe.DynamicAccess<String> = list.cache;
		var need = [];
		Modules.fetch = url -> {
			var file = cache.get(url);
			// (one not cached yet: empty for now, so the rest of the graph is found in this round too)
			if (file == null) {
				if (need.indexOf(url) < 0) need.push(url);
				return "";
			}
			return sys.io.File.getContent(file);
		};
		for (root in (list.roots : Array<Dynamic>)) {
			var url:String = root.url;
			var r = try {
				var src = Modules.fetch(url);
				if (root.kind == "script") Resolve.create(Parser.program(src, Parser.SCRIPT), src);
				else {
					Modules.reset();
					if (root.importmap != null) Modules.importMap(haxe.Json.stringify(Reflect.field(list.importmaps, root.importmap)), url);
					Modules.link(Modules.load(url));
				}
				"ok";
			} catch (e:Dynamic) "fail " + Seed.consoleText(e);
			Sys.println((need.length > 0 && r != "ok" ? "fail (not all cached yet) " + r : r) + " " + url);
		}
		for (url in need) Sys.println("need " + url);
	}
}
