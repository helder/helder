import haxe.io.Bytes;
import helder.engine.css.CssMedia;
import helder.engine.css.CssSheet;
import helder.engine.ui.box.PagedView;

typedef Sheet = {
	?format:String,
	// CSS lengths; numbers are pixels, a margin's points
	?width:Dynamic,
	?height:Dynamic,
	?landscape:Bool,
	?margin:Dynamic,
	?printBackground:Bool
}

// A tab's document on pages, as a PDF; a page size and margins of its own
// (@page) win over those asked for
@:access(Tab)
class Print {
	static final FORMATS:Map<String, Array<Float>> = [
		"letter" => [612, 792], "legal" => [612, 1008], "tabloid" => [792, 1224], "ledger" => [1224, 792], "a0" => [2383.94, 3370.39], "a1" => [1683.78, 2383.94],
		"a2" => [1190.55, 1683.78], "a3" => [841.89, 1190.55], "a4" => [595.28, 841.89], "a5" => [419.53, 595.28], "a6" => [297.64, 419.53]
	];

	public static function pdf(tab:Tab, s:Sheet):{bytes:Bytes, pages:Int} {
		var f = FORMATS.get((s.format ?? "A4").toLowerCase());
		if (f == null) throw 'No page format ${s.format}';
		var w = pixels(s.width, 1) ?? f[0] / 0.75, h = pixels(s.height, 1) ?? f[1] / 0.75;
		if (s.landscape == true) {
			var t = w;
			w = h;
			h = t;
		}
		if (!(w >= 1 && h >= 1)) throw "A page needs a width and a height";
		var m = margins(s.margin), css = '@page { size: ${w}px ${h}px; margin: ${[for (v in m) v + "px"].join(" ")} }';
		if (s.printBackground == false) css += " *, ::before, ::after { background: none !important }";
		var media:CssMediaContext = {type: "print", width: w - m[1] - m[3], height: h - m[0] - m[2], resolution: 1, color: 8};
		var user = [CssSheet.parse(css, User)], fonts = tab.shared.fonts;
		for (i in 0...5) {
			tab.missing.resize(0);
			tab.fontsDue = false;
			var view = new PagedView(tab.page.document, {url: tab.base, load: tab.load, image: tab.image, font: tab.font, fonts: fonts, media: media, user: user});
			view.layout();
			var due = tab.fontsDue ? tab.due(view.styles.fontFaces) : [];
			tab.shared.net.all(due, "Font");
			// (backgrounds are asked for as they are drawn)
			var bytes = due.length > 0 && i < 4 ? null : view.pdf();
			if (bytes != null && (tab.missing.length == 0 || i == 4)) return {bytes: bytes, pages: view.pages.length};
			tab.shared.net.all([for (x in tab.missing) x.url], "Image");
		}
		throw "unreachable";
	}

	// top, right, bottom, left
	static function margins(v:Dynamic):Array<Float> {
		if (v == null || Std.isOfType(v, Float) || Std.isOfType(v, String)) {
			var all = pixels(v, 1 / 0.75) ?? 0.0;
			return [all, all, all, all];
		}
		return [for (x in [v.top, v.right, v.bottom, v.left]) pixels(x, 1 / 0.75) ?? 0.0];
	}

	// a number of units, or a length as CSS writes it
	static function pixels(v:Dynamic, unit:Float):Null<Float> {
		if (v == null) return null;
		if (Std.isOfType(v, Float)) return (v : Float) * unit;
		var r = ~/^\s*([0-9.]+)\s*(px|pt|pc|in|cm|mm|)\s*$/i;
		if (!r.match(Std.string(v))) throw 'Not a length: $v';
		return Std.parseFloat(r.matched(1)) * switch r.matched(2).toLowerCase() {
			case "px": 1;
			case "pt": 96 / 72;
			case "pc": 16;
			case "in": 96;
			case "cm": 96 / 2.54;
			case "mm": 96 / 25.4;
			case _: unit;
		}
	}
}
