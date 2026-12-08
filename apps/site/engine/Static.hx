package engine;

import haxe.crypto.Md5;
import haxe.io.Path;
import helder.core.css.Css;
import helder.core.css.CssDeclaration;
import helder.core.css.CssRule;
import helder.engine.css.CssScope;
import helder.engine.dom.Document;
import helder.engine.ui.HtmlView;
import helder.view.Render;
import sys.FileSystem;
import sys.io.File;

// A page as files: its markup rendered into a document and written as HTML
@:typescript
class Static {
	@:typescript public static function html(head:HtmlView, body:HtmlView):String {
		var doc = new Document().implementation.createHTMLDocument();
		doc.documentElement.setAttribute("lang", "en");
		doc.head.innerHTML = "";
		Render.render(head, doc.head);
		Render.render(body, doc.body);
		return "<!doctype html>\n" + doc.documentElement.outerHTML + "\n";
	}

	// a CSS module's text, its names scoped as the build scoped them
	// (root: the project's folder, what the names are hashed from)
	@:typescript public static function css(file:String, root:String):String {
		var m = CssScope.compile(FileSystem.fullPath(file), {root: FileSystem.fullPath(root)});
		for (d in m.diagnostics) if (d.severity == Error) throw '${d.file}:${d.line}: ${d.message}';
		return [for (r in m.rules) rule(r)].join("\n") + "\n";
	}

	// a file's text ("": there is none)
	@:typescript public static function read(file:String):String
		return FileSystem.exists(file) ? File.getContent(file) : "";

	// for a file's URL: Cloudflare has browsers keep a file for hours
	@:typescript public static function hash(file:String):String
		return Md5.make(File.getBytes(file)).toHex().substr(0, 8);

	@:typescript public static function write(file:String, text:String) {
		FileSystem.createDirectory(Path.directory(file));
		File.saveContent(file, text);
	}

	@:typescript public static function copy(from:String, to:String) {
		FileSystem.createDirectory(to);
		for (f in FileSystem.readDirectory(from)) File.copy('$from/$f', '$to/$f');
	}

	static function rule(r:CssRule):String
		return switch r {
			case Qualified(prelude, ds, rules): Css.serialize(prelude) + "{" + declarations(ds) + [for (r in rules) rule(r)].join("") + "}";
			case At(name, prelude, null): '@$name${Css.serialize(prelude)};';
			case At(name, prelude, block): '@$name${Css.serialize(prelude)}{' + [for (r in block) rule(r)].join("") + "}";
			case Declarations(ds): declarations(ds);
		}

	static function declarations(ds:Array<CssDeclaration>):String
		return [for (d in ds) d.name + ":" + Css.serialize(d.value) + (d.important ? "!important" : "") + ";"].join("");
}
