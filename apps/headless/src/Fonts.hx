import haxe.crypto.Crc32;
import haxe.io.Bytes;
import helder.engine.css.CssSheet.CssFontFace;
import helder.engine.css.CssUrl;
import helder.engine.text.FontFaces.FontFaceDescriptors;
import helder.engine.text.FontFile;
import helder.engine.ui.box.FontMatch;

using StringTools;

// Every page's fonts: a web font parsed once, the same FontFile for each
// document that names it, so that its glyphs stay in the atlas.
class Fonts extends FontMatch {
	static inline var MAX = 64;

	final parsed = new Map<String, Array<FontFile>>();
	final order:Array<String> = [];

	override function add(data:Bytes, family:Null<String>, weight:Null<String>, stretch:Null<String>, style:Null<String>, ranges:Null<String>):Array<FontFile> {
		var key = [Std.string(data.length), Std.string(Crc32.make(data)), family, weight, stretch, style, ranges].join("|");
		var files = parsed.get(key);
		if (files != null) {
			for (f in files) faces.add(family ?? f.family, f, FontFaceDescriptors.parse(f, weight, stretch, style, ranges));
			return files;
		}
		files = super.add(data, family, weight, stretch, style, ranges);
		parsed.set(key, files);
		order.push(key);
		if (order.length > MAX) parsed.remove(order.shift());
		return files;
	}

	// the one file of each rule to fetch, where the document has a character of its unicode-range
	public static function wanted(rules:Array<CssFontFace>, text:() -> String):Array<String> {
		var out = [], chars:Null<Map<Int, Bool>> = null;
		for (r in rules) {
			var src = "", ranges = "";
			for (d in r.descriptors) switch d.name.toLowerCase() {
				case "src": src = helder.core.css.Css.serialize(d.value);
				case "unicode-range": ranges = helder.core.css.Css.serialize(d.value).trim();
				case _:
			}
			var url = best(src);
			if (url == null) continue;
			if (ranges != "") {
				if (chars == null) {
					chars = [];
					for (c in new haxe.iterators.StringIteratorUnicode(text())) chars.set(c, true);
				}
				if (!within(FontFaceDescriptors.unicodeRanges(ranges), chars)) continue;
			}
			out.push(CssUrl.resolve(r.url, url));
		}
		return out;
	}

	static function within(ranges:Null<Array<Int>>, chars:Map<Int, Bool>):Bool {
		if (ranges == null) return true;
		for (c in chars.keys()) {
			var i = 0;
			while (i + 1 < ranges.length) {
				if (c >= ranges[i] && c <= ranges[i + 1]) return true;
				i += 2;
			}
		}
		return false;
	}

	// (woff2, else the first of a format there is a reader for)
	static function best(src:String):Null<String> {
		var url = ~/url\(\s*["']?([^"')]+?)["']?\s*\)/, rest = src, first:Null<String> = null;
		while (url.match(rest)) {
			var u = url.matched(1);
			rest = url.matchedRight();
			if (u.startsWith("data:")) return null;
			var path = u.split("#")[0].split("?")[0].toLowerCase();
			if (path.endsWith(".eot") || path.endsWith(".svg")) continue;
			if (path.endsWith(".woff2")) return u;
			if (first == null) first = u;
		}
		return first;
	}
}
