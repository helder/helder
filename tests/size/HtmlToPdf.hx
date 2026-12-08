import haxe.io.Bytes;
import haxe.io.Path;
import helder.core.Bitmap;
import helder.core.css.Css;
import helder.engine.css.CssMedia;
import helder.engine.css.CssSheet;
import helder.engine.dom.Dom;
import helder.web.image.Image;
import helder.engine.ui.box.PagedView;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// An HTML file laid out on pages (PagedView) and written as a PDF: the size
// lane's pdf program and the pdf-docs lane's writer.
// HtmlToPdf <input.html> [-o out.pdf] [--stylesheet <css>]...
class HtmlToPdf {
	static function main() {
		final args = Sys.args();
		var input = null, out = null, user = [];
		var i = 0;
		while (i < args.length) {
			switch args[i++] {
				case "-o": out = args[i++];
				case "--stylesheet":
					final s = args[i++];
					final decoded = Css.decode(File.getBytes(s));
					user.push(CssSheet.parse(decoded.text, User, {url: url(s), loadBytes: u -> sheet(read(u)), encoding: decoded.encoding}));
				case a: input = a;
			}
		}
		if (input == null) fail("usage: HtmlToPdf <input.html> [-o out.pdf] [--stylesheet <css>]");
		final text = File.getContent(input);
		final doc = ~/\.(xht|xhtml|xml)$/i.match(input) ? Dom.parseXml(text) : Dom.parse(text);
		final view = new PagedView(doc, {
			url: url(input),
			media: CssMedia.PRINT,
			user: user,
			load: u -> read(u)?.toString(),
			loadBytes: u -> sheet(read(u)),
			font: read,
			image: u -> {
				if (u.toLowerCase().split("?")[0].endsWith(".svg")) return null;
				final b = read(u);
				final bitmap = b == null ? null : try Image.decode(b).toBitmap() catch (_:Dynamic) null;
				// (its file kept: a JPEG or PNG written into the PDF as it is)
				if (bitmap != null) bitmap.source = b;
				bitmap;
			}
		});
		view.layout();
		File.saveBytes(out ?? Path.withExtension(input, "pdf"), view.pdf());
	}

	static function fail(message:String) {
		Sys.stderr().writeString(message + "\n");
		Sys.exit(1);
	}

	static function sheet(bytes:Null<Bytes>):Null<{bytes:Bytes, ?charset:String}>
		return bytes == null ? null : {bytes: bytes};

	static function url(path:String):String
		return "file://" + FileSystem.fullPath(path).split("\\").join("/");

	// (a file: URL's file, its query and fragment aside)
	static function read(u:String):Null<Bytes> {
		if (!u.startsWith("file://")) return null;
		var p = u.substr(7);
		for (c in ["?", "#"]) {
			final k = p.indexOf(c);
			if (k >= 0) p = p.substr(0, k);
		}
		p = p.urlDecode();
		return FileSystem.exists(p) && !FileSystem.isDirectory(p) ? File.getBytes(p) : null;
	}
}
