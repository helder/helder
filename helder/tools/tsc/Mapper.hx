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
		if (file.endsWith(".hx")) {
			final cached = helders(source, file);
			final dts = cached != null ? cache(source, file) : compiled(file, content);
			return {text: cached ?? File.getContent(dts), extension: ".ts", mappings: spans(dts, content)};
		}
		if (!file.endsWith(".module.css")) throw '$file: not a file helder maps';
		final css = CssScope.typescript(Path.normalize(file), {root: root ?? Sys.getCwd(), read: f -> f == file ? content : FileSystem.exists(f) ? File.getContent(f) : null});
		final bytes = Bytes.ofString(content);
		return {
			text: css.source,
			extension: ".ts",
			// (each class's key to its first place in the file: go to definition from styles.name to its rule)
			mappings: !utf8 ? [] : [
				for (k in css.marks) {
					final o = offset(content, k.start), n = Bytes.ofString(k.name);
					if (o + n.length <= bytes.length && bytes.getString(o, n.length) == k.name) [Bytes.ofString(css.source.substr(0, k.at)).length, n.length, o, n.length, 1];
				}
			],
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
	public static function declared(file:String, content:String):String
		return File.getContent(compiled(file, content));

	// (its declaration file, written)
	static function compiled(file:String, content:String):String {
		final at = hx(file, content);
		final out = Path.join([helder.tools.compiler.Compiler.cache(), "declarations", "hx", haxe.crypto.Md5.encode(file).substr(0, 16)]);
		final p = new sys.io.Process(Sys.programPath(), ["--declarations", "--cp", at.cp, "--out", out, at.decl]);
		p.stdin.close();
		final err = p.stderr.readAll().toString(), std = p.stdout.readAll().toString();
		final code = p.exitCode();
		p.close();
		if (code != 0) throw '$file: its declarations could not be made\n' + [for (l in (std + err).split("\n")) if (l.trim() != "" && l.indexOf(": Warning :") < 0) l].join("\n");
		return Path.join([out, at.decl.split(".").slice(3).join("_") + ".d.ts"]);
	}

	// (the declarations' names in the .hx, beside their file (helder.tools.tsc.api.Declarations' mappings):
	// those whose span in content, the editor's text, still has the name, as one wrong span fails the file;
	// none where positions are UTF-16's)
	static function spans(dts:String, content:String):Array<Array<Int>> {
		if (!utf8) return [];
		final all:Array<Array<Int>> = try haxe.Json.parse(File.getContent(dts + ".mappings.json")) catch (_:Dynamic) [];
		final bytes = Bytes.ofString(content), text = File.getBytes(dts);
		return [for (s in all) if (s[2] + s[3] <= bytes.length && s[0] + s[1] <= text.length && same(bytes, s[2], s[3], text, s[0], s[1])) s];
	}

	// (whether a span in content holds the name the text's span has: the same bytes, or the constructor's new)
	static function same(a:Bytes, at:Int, length:Int, b:Bytes, bt:Int, bl:Int):Bool {
		final name = a.getString(at, length);
		return name == b.getString(bt, bl) || name == "new" && b.getString(bt, bl) == "constructor";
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
