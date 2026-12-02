package helder.tools.tsc.check;

import haxe.io.Path;
import sys.FileSystem;

using StringTools;

// The Haxe modules a program reaches: its own (`import {Score} from
// "./game/Score.hx"`: their declarations made, helder.tools.tsc.Mapper.declared,
// their class path given to the build, cps) and helder's (what its roots'
// index.ts re-export: their declarations from helder's cache,
// Mapper.helders, and the modules those import in turn, which tsgo reads
// as declarations and the walk does not), each laid over tsgo's files
// beside its module (X.d.hx.ts: TypeScript's arbitrary-extension
// declarations).
class HaxeModules {
	public final overlay:Dynamic = {};
	public var revision(default, null) = 0;
	public final cps:Array<String> = [];
	public final files:Array<String> = [];
	public final modules:Array<String> = [];
	// (helder's modules' declarations in its cache: a build after they are written again sees them)
	public final cached:Array<String> = [];

	// helder's sources (the frontend's: Frontend.source)
	public static var source:Null<String> = null;

	public function new() {}

	public function discover(importer:String, name:String) {
		helders();
		if (!name.endsWith(".hx")) return;
		if (!Path.isAbsolute(name) && !name.startsWith("./") && !name.startsWith("../")) return;
		var file = Path.normalize(Path.isAbsolute(name) ? name : Path.join([Path.directory(importer), name]));
		if (files.contains(file) || !FileSystem.exists(file)) return;
		if (own(file)) return;
		var content = sys.io.File.getContent(file);
		var at = helder.tools.tsc.Mapper.hx(file, content);
		files.push(file);
		modules.push(at.module);
		if (!cps.contains(at.cp)) cps.push(at.cp);
		Reflect.setField(overlay, file.substr(0, file.length - 3) + ".d.hx.ts", helder.tools.tsc.Mapper.declared(file, content));
		revision++;
	}

	// (helder's modules, every one's cached declarations laid over at once, the
	// first time the program imports anything: a library's index.ts reached
	// only through its package's name, helder/engine, is no file the walk
	// reads. A cache file's name is its module's path, "_" for "/": no
	// folder or module of helder's has one)
	var laid = false;

	function helders() {
		if (laid || source == null) return;
		laid = true;
		final dir = helder.tools.tsc.Generator.dir(source), home = FileSystem.fullPath(helder.tools.compiler.Roots.home(source) ?? source);
		for (n in (try FileSystem.readDirectory(dir) catch (_:Dynamic) [])) {
			if (!n.startsWith("helder_") || !n.endsWith(".d.ts")) continue;
			final file = Path.normalize(Path.join([home, n.substr(0, n.length - 5).split("_").join("/") + ".hx"]));
			if (files.contains(file) || !FileSystem.exists(file)) continue;
			files.push(file);
			cached.push(Path.join([dir, n]));
			Reflect.setField(overlay, file.substr(0, file.length - 3) + ".d.hx.ts", sys.io.File.getContent(Path.join([dir, n])));
			revision++;
		}
	}

	// (one of helder's modules: its cached declarations laid over, the
	// modules they import too; false: not one of helder's)
	function own(file:String):Bool {
		var text = source == null ? null : helder.tools.tsc.Mapper.helders(source, file);
		if (text == null) return false;
		files.push(file);
		cached.push(helder.tools.tsc.Mapper.cache(source, file));
		Reflect.setField(overlay, file.substr(0, file.length - 3) + ".d.hx.ts", text);
		revision++;
		var from = ~/from\s+"(\.{1,2}\/[^"]*\.hx)"/g, at = 0;
		while (from.matchSub(text, at)) {
			at = from.matchedPos().pos + from.matchedPos().len;
			var next = Path.normalize(Path.join([Path.directory(file), from.matched(1)]));
			if (!files.contains(next) && FileSystem.exists(next)) own(next);
		}
		return true;
	}
}
