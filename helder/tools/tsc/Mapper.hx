package helder.tools.tsc;

import haxe.io.Bytes;
import haxe.io.Path;
import helder.engine.css.CssScope;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// helder as tsgo's content mapper (`<compiler> --content-mapper`, started by
// helder/tools/tsc/mapper.mjs: helder's package.json's
// typescript.contentMapper): what TypeScript reads for the files it cannot,
// over JSON-RPC on stdio (Content-Length framed):
//
//   *.hx           a Haxe module's declarations (Libraries' helder.lib.hx.*):
//                  helder's own from its cache (Generator), what its roots'
//                  index.ts re-export; a program's own made when asked
//   *.module.css   its names (CssScope.typescript)
//
// tsgo starts it only for a configured project (tsc -p, an editor) given
// --runExternalCode; helder's own builds lay the same text over tsgo's
// files themselves (check.Project: X.d.hx.ts beside each module).
class Mapper {
	// (each project's directory, by its handle)
	static final projects = new Map<String, String>();
	static var utf8 = false;

	public static function serve(source:String) {
		final input = Sys.stdin(), output = Sys.stdout();
		while (true) {
			var length = -1;
			try while (true) {
				final line = input.readLine().trim();
				if (line == "") break;
				if (line.toLowerCase().startsWith("content-length:")) length = Std.parseInt(line.substr(15).trim());
			} catch (_:haxe.io.Eof) return;
			if (length < 0) continue;
			final message:Dynamic = haxe.Json.parse(input.read(length).toString());
			if (message.id == null) {
				if (message.method == "exit") return;
				continue;
			}
			final reply:Dynamic = {jsonrpc: "2.0", id: message.id};
			try reply.result = answer(source, message.method, message.params)
			catch (e:Dynamic) reply.error = {code: -32603, message: Std.string(e)};
			final body = Bytes.ofString(haxe.Json.stringify(reply));
			output.writeString('Content-Length: ${body.length}\r\n\r\n');
			output.write(body);
			output.flush();
		}
	}

	static function answer(source:String, method:String, params:Dynamic):Dynamic
		return switch method {
			case "initialize":
				final encodings:Null<Array<Dynamic>> = params.positionEncodings;
				utf8 = encodings != null && encodings.contains("utf-8");
				{positionEncoding: utf8 ? "utf-8" : "utf-16", diagnosticSource: "helder"};
			case "openProject":
				projects.set(Std.string(params.projectHandle), Path.directory(params.configFileName));
				{};
			case "closeProject":
				projects.remove(Std.string(params.projectHandle));
				{};
			case "transform":
				transform(source, params.fileName, params.content, projects.get(Std.string(params.projectHandle)));
			case "shutdown": null;
			case _: throw 'unknown method $method';
		}

	static function transform(source:String, file:String, content:String, root:Null<String>):Dynamic {
		if (file.endsWith(".hx")) return {text: helders(source, file) ?? declared(file, content), extension: ".ts"};
		if (!file.endsWith(".module.css")) throw '$file: not a file helder maps';
		final css = CssScope.typescript(Path.normalize(file), {root: root ?? Sys.getCwd(), read: f -> f == file ? content : FileSystem.exists(f) ? File.getContent(f) : null});
		return {
			text: css.source,
			extension: ".ts",
			diagnostics: [
				for (d in css.diagnostics)
					if (d.file == file) {messageText: d.message, start: offset(content, d.start), length: offset(content, d.end) - offset(content, d.start), code: 1}
			]
		};
	}

	// (one of helder's modules: its declarations from helder's cache, written
	// again when stale; null: not one of helder's, or one no index.ts re-exports)
	public static function helders(source:String, file:String):Null<String> {
		final cached = cache(source, file);
		if (cached == null) return null;
		Generator.ensure(source);
		return FileSystem.exists(cached) ? File.getContent(cached) : null;
	}

	// (where helder's cache has a module's declarations: <its path with _>.d.ts; null: not under helder's roots)
	public static function cache(source:String, file:String):Null<String> {
		final full = Path.normalize(FileSystem.fullPath(file));
		final root = Lambda.find(helder.tools.compiler.Roots.roots(source), r -> full.startsWith(Path.normalize(r) + "/"));
		if (root == null) return null;
		return Path.join([Generator.dir(source), Path.withoutExtension(full.substr(Path.normalize(root).length + 1)).split("/").join("_") + ".d.ts"]);
	}

	// (a Haxe module's declarations: a compile of its declaration class, its
	// class path what its package leaves of its directory)
	public static function declared(file:String, content:String):String {
		final at = hx(file, content);
		final out = Path.join([helder.tools.compiler.Compiler.cache(), "declarations", "hx", haxe.crypto.Md5.encode(file).substr(0, 16)]);
		final p = new sys.io.Process(Sys.programPath(), ["--declarations", "--cp", at.cp, "--out", out, at.decl]);
		p.stdin.close();
		final err = p.stderr.readAll().toString(), std = p.stdout.readAll().toString();
		final code = p.exitCode();
		p.close();
		if (code != 0) throw '$file: its declarations could not be made\n' + [for (l in (std + err).split("\n")) if (l.trim() != "" && l.indexOf(": Warning :") < 0) l].join("\n");
		return File.getContent(Path.join([out, at.decl.split(".").slice(3).join("_") + ".d.ts"]));
	}

	// (a Haxe module's class path and declaration class: helder.lib.hx.<module>)
	public static function hx(file:String, content:String):{cp:String, module:String, decl:String} {
		final full = Path.normalize(FileSystem.fullPath(file));
		final declared = ~/^\s*package\s+([\w.]+)\s*;/m;
		final pack = declared.match(content) ? declared.matched(1).split(".") : [];
		var cp = Path.directory(full);
		for (_ in pack) cp = Path.directory(cp);
		final module = pack.concat([Path.withoutExtension(Path.withoutDirectory(full))]).join(".");
		return {cp: cp, module: module, decl: "helder.lib.hx." + module};
	}

	// (a string index as the position encoding counts it)
	static function offset(text:String, index:Int):Int
		return utf8 ? Bytes.ofString(text.substr(0, index)).length : index;
}
