package helder.tools.tsc.check;

import haxe.io.Path;
import helder.engine.css.CssDiagnostic;
import helder.engine.css.CssScope;
import sys.FileSystem;

using StringTools;

private typedef Candidate = {source:Null<String>, module:Null<CssScopeTypeScript>};

class CssModules {
	public final root:String;
	public final overlay:Dynamic = {};
	public var revision(default, null) = 0;
	public final active:Map<String, CssScopeTypeScript> = [];
	final candidates:Map<String, Candidate> = [];
	final virtualSources:Map<String, Bool> = [];

	public function new(root:String) this.root = FileSystem.fullPath(root);

	public function synthetic(file:String):Bool return virtualSources.exists(file);

	// (the files the modules found so far read: a next build keeps them while these are unchanged)
	public function sources():Array<String>
		return [for (c in candidates) if (c.module != null) for (f in c.module.files) f];

	// Compile-time dense integer slot IDs (0..N-1) for all scoped classes across active CSS modules,
	// plus pre-bound class string -> slot ID arrays (including multi-class `composes` expansions).
	public function slots():{tokens:Array<String>, bindings:Array<{value:String, slots:Array<Int>}>} {
		var mods = [for (m in active) m];
		mods.sort((a, b) -> Reflect.compare(a.files[0], b.files[0]));
		var tokens:Array<String> = [];
		var tokenToSlot = new Map<String, Int>();
		var bindings:Array<{value:String, slots:Array<Int>}> = [];
		var seenBindings = new Map<String, Bool>();
		for (m in mods) {
			if (m.signature == "") continue;
			for (line in m.signature.split("\n")) {
				var eq = line.indexOf("=");
				if (eq < 0) continue;
				var value = line.substr(eq + 1);
				if (value == "") continue;
				var ids:Array<Int> = [];
				var i = 0, n = value.length;
				while (i < n) {
					while (i < n && value.fastCodeAt(i) <= 32) i++;
					var start = i;
					while (i < n && value.fastCodeAt(i) > 32) i++;
					if (i > start) {
						var tok = value.substring(start, i);
						var id = tokenToSlot.get(tok);
						if (id == null) {
							id = tokens.length;
							tokens.push(tok);
							tokenToSlot.set(tok, id);
						}
						if (!ids.contains(id)) ids.push(id);
					}
				}
				if (ids.length > 0 && !seenBindings.exists(value)) {
					seenBindings.set(value, true);
					bindings.push({value: value, slots: ids});
				}
			}
		}
		return {tokens: tokens, bindings: bindings};
	}

	// Seed the virtual declarations where tsgo will look for them. Its
	// resolver still decides which substitution or fallback wins.
	public function discover(importer:String, name:String, options:Dynamic) {
		if (Path.isAbsolute(name)) add(name);
		else if (name.startsWith("./") || name.startsWith("../")) add(Path.join([Path.directory(importer), name]));
		else {
			var paths:Dynamic = options.paths;
			var base:Null<String> = options.baseUrl;
			if (paths != null) {
				var key = name, capture = "";
				if (!Reflect.hasField(paths, key)) {
					key = null;
					var longest = -1;
					for (pattern in Reflect.fields(paths)) {
						var star = pattern.indexOf("*");
						if (star <= longest) continue;
						var prefix = pattern.substr(0, star), suffix = pattern.substr(star + 1);
						if (name.length < prefix.length + suffix.length || !name.startsWith(prefix) || !name.endsWith(suffix)) continue;
						key = pattern;
						longest = star;
						capture = name.substr(star, name.length - star - suffix.length);
					}
				}
				if (key != null) {
					var directory = base ?? options.pathsBasePath ?? Sys.getCwd();
					var substitutions:Array<String> = Reflect.field(paths, key);
					for (path in substitutions) {
						var star = path.indexOf("*");
						if (star >= 0) path = path.substr(0, star) + capture + path.substr(star + 1);
						add(Path.isAbsolute(path) ? path : Path.join([directory, path]));
					}
				}
			}
			if (base != null) add(Path.join([base, name]));
		}
	}

	function add(path:String) {
		if (!path.endsWith(".css") || !FileSystem.exists(path) || FileSystem.isDirectory(path)) return;
		path = Path.normalize(path);
		var declaration = path.substr(0, path.length - 4) + ".d.css.ts";
		if (candidates.exists(declaration)) return;
		var css = path.endsWith(".module.css") ? CssScope.typescript(Path.normalize(FileSystem.fullPath(path)), {root: root}) : null;
		var source = css == null ? null : Path.normalize(FileSystem.fullPath(path)) + ".helder.ts";
		if (source != null) while (FileSystem.exists(source)) source += ".ts";
		candidates.set(declaration, {source: source, module: css});
		Reflect.setField(overlay, declaration, css == null ? "export {};" : css.declaration);
		if (source != null) {
			virtualSources.set(source, true);
			Reflect.setField(overlay, source, css.source);
		}
		revision++;
	}

	public function resolve(target:String, watch:Array<String>, fail:String->Dynamic):Null<String> {
		var candidate = candidates.get(target);
		if (candidate == null) return null;
		var css = candidate.module;
		if (css == null) return fail('only *.module.css imports are supported');
		if (active.exists(candidate.source)) return candidate.source;
		active.set(candidate.source, css);
		for (file in css.files) if (!watch.contains(file)) watch.push(file);
		return candidate.source;
	}

	public function report() {
		var errors = [];
		for (css in active) for (d in css.diagnostics) {
			var message = '${Project.relative(d.file)}:${d.line}:${d.column}: TSHX001: ${d.message}';
			if (d.severity == Error) errors.push(message) else Sys.stderr().writeString(message + "\n");
		}
		if (errors.length > 0) throw errors.join("\n");
	}
}
