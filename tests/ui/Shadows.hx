import helder.core.Color;
import helder.engine.ui.Style.ShadowLayer;
import helder.engine.ui.Style.Tint;

// CSS's shadows as a style's layers, the first on top: the checks' cases
// are written as CSS writes them ("0 2 8 #00000040", "inset 0 1px 3px
// rgba(0, 0, 0, 0.3)", several by commas; none: none), boxes.json's as
// Chromium draws them. No colour: the text's (currentColor).
class Shadows {
	public static function parse(css:String):Array<ShadowLayer> {
		if (StringTools.trim(css) == "none") return [];
		return [for (part in split(css, ",".code)) one(part, css)];
	}

	static function one(part:String, whole:String):ShadowLayer {
		var lengths:Array<Float> = [], color:Null<Color> = null, inset = false;
		for (p in split(part, " ".code)) {
			if (p == "inset") {
				inset = true;
				continue;
			}
			var f = Std.parseFloat(StringTools.replace(p, "px", ""));
			if (!Math.isNaN(f)) {
				lengths.push(f);
				continue;
			}
			color = Color.tryParse(p);
			if (color == null) throw "Shadows.parse: " + whole;
		}
		if (lengths.length < 2 || lengths.length > 4) throw "Shadows.parse: " + whole;
		return {
			x: lengths[0],
			y: lengths[1],
			blur: lengths.length > 2 ? lengths[2] : 0,
			spread: lengths.length > 3 ? lengths[3] : 0,
			color: color == null ? Tint.current : (color : Tint),
			inset: inset
		};
	}

	// (the parts of s between separators outside parentheses, empty ones left out)
	static function split(s:String, sep:Int):Array<String> {
		var out = [], depth = 0, start = 0;
		for (i in 0...s.length + 1) {
			var c = i < s.length ? StringTools.fastCodeAt(s, i) : sep;
			if (c == "(".code) depth++ else if (c == ")".code) depth-- else if (depth == 0 && (c == sep || sep == " ".code && c == "\t".code)) {
				var p = StringTools.trim(s.substring(start, i));
				if (p != "") out.push(p);
				start = i + 1;
			}
		}
		return out;
	}
}
