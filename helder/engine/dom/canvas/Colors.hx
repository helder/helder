package helder.engine.dom.canvas;

// CSS colours as Canvas 2D reads and writes them: read by helder.engine.css's
// CssColors (CSS's own grammar, its tokenizer's), currentcolor black, a
// system colour and var() not one; serialized as the browser does
// (#rrggbb when opaque, else rgba(r, g, b, a)).
class Colors {
	public static function parse(s:String):Null<Int> {
		var v = StringTools.trim(s).toLowerCase();
		if (v == "currentcolor") return 0xFF000000;
		if (StringTools.startsWith(v, "var(") || v == "canvas" || v == "canvastext") return null;
		return helder.core.css.CssColors.argb(s);
	}

	public static function serialize(c:Int):String {
		var a = (c >>> 24) & 255, r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
		if (a == 255) return "#" + StringTools.hex(r, 2).toLowerCase() + StringTools.hex(g, 2).toLowerCase() + StringTools.hex(b, 2).toLowerCase();
		// (the alpha as the browser prints it: the shortest decimal that rounds back to the byte)
		var alpha = "0";
		if (a > 0) {
			var two = Math.round(a / 255 * 100) / 100;
			alpha = Std.int(Math.round(two * 255)) == a ? Std.string(two) : Std.string(Math.round(a / 255 * 1000) / 1000);
		}
		return 'rgba($r, $g, $b, $alpha)';
	}
}
