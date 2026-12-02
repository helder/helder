package helder.tools.tsc.check;

import haxe.io.Path;
import sys.FileSystem;

using StringTools;

// The Haxe modules a program imports (`import {Score} from "./game/Score.hx"`):
// each one's declarations (helder.tools.tsc.Mapper.declared) laid over tsgo's
// files beside it (X.d.hx.ts: TypeScript's arbitrary-extension
// declarations), its class path given to the build (cps).
class HaxeModules {
	public final overlay:Dynamic = {};
	public var revision(default, null) = 0;
	public final cps:Array<String> = [];
	public final files:Array<String> = [];
	public final modules:Array<String> = [];

	public function new() {}

	public function discover(importer:String, name:String) {
		if (!name.endsWith(".hx")) return;
		if (!Path.isAbsolute(name) && !name.startsWith("./") && !name.startsWith("../")) return;
		var file = Path.normalize(Path.isAbsolute(name) ? name : Path.join([Path.directory(importer), name]));
		if (files.contains(file) || !FileSystem.exists(file)) return;
		var content = sys.io.File.getContent(file);
		var at = helder.tools.tsc.Mapper.hx(file, content);
		files.push(file);
		modules.push(at.module);
		if (!cps.contains(at.cp)) cps.push(at.cp);
		Reflect.setField(overlay, file.substr(0, file.length - 3) + ".d.hx.ts", helder.tools.tsc.Mapper.declared(file, content));
		revision++;
	}
}
