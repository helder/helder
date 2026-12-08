package helder.engine.ui;

// How an attribute of
// markup becomes an HTML attribute or a DOM property, the style's
// serialization, escaping, void and raw text elements.
//
// Attributes, as Solid has them: class (or className), for (or htmlFor), a
// boolean attribute (hidden, disabled, checked, ...: present when true,
// absent when false or null), data-* and aria-* (attributes, true written
// "true"), any other name an attribute, null or false removing it. A few
// names are DOM properties, set as properties by the DOM renderer and
// written as what the parser makes of them by the static one: value (a
// textarea's content, else the attribute), checked, selected, muted,
// indeterminate, innerHTML (raw markup), textContent (text).
//
// The style: a string, as written, or an object of properties
// ({color: "red", fontSize: 12}: names in camelCase or as CSS has them,
// numbers in px but for the unitless properties, null leaving one out).
@:hxmc.memo
class Html {
	// elements without content or end tag
	public static final VOID = [for (k in "area base br col embed hr img input link meta source track wbr".split(" ")) k => true];

	// boolean attributes (present or absent)
	public static final BOOLEAN = [for (k in ("allowfullscreen async autofocus autoplay checked controls default defer disabled formnovalidate"
		+ " hidden inert ismap itemscope loop multiple muted nomodule novalidate open playsinline readonly required reversed selected").split(" ")) k => true];

	// names the DOM renderer sets as properties
	public static final PROPERTIES = [for (k in "value checked selected muted indeterminate innerHTML textContent".split(" ")) k => true];

	// SVG's own elements (made in its namespace; an element whose name both
	// have, a, title, style or script, is SVG's when written svg:a)
	public static final SVG = [for (k in ("svg animate animateMotion animateTransform circle clipPath defs desc ellipse feBlend feColorMatrix"
		+ " feComposite feFlood feGaussianBlur feMerge feMergeNode feOffset filter foreignObject g image line linearGradient marker"
		+ " mask path pattern polygon polyline radialGradient rect stop symbol text textPath tspan use").split(" ")) k => true];

	public static inline final SVG_NS = "http://www.w3.org/2000/svg";

	// CSS properties whose numbers have no unit
	static final UNITLESS = [for (k in ("opacity z-index flex flex-grow flex-shrink font-weight line-height order zoom orphans widows tab-size"
		+ " column-count fill-opacity stroke-opacity stroke-width aspect-ratio").split(" ")) k => true];

	// a markup attribute's HTML name: class for className, for for htmlFor
	public static inline function attributeName(name:String):String
		return name == "className" ? "class" : name == "htmlFor" ? "for" : name;

	// an attribute's value as written (null: absent)
	public static function attributeValue(name:String, v:Dynamic):Null<String> {
		if (v == null) return null;
		// (false itself, not 0: tabindex={0})
		var no = Std.isOfType(v, Bool) && v == false;
		if (BOOLEAN.exists(name)) return no || v == "false" ? null : "";
		if (no && !StringTools.startsWith(name, "aria-") && !StringTools.startsWith(name, "data-")) return null;
		return Std.string(v);
	}

	// a tag's element name and whether it is SVG's (svg:a: a, SVG's)
	public static inline function isSvgTag(tag:String):Bool
		return SVG.exists(tag) || StringTools.startsWith(tag, "svg:");

	public static inline function localName(tag:String):String
		return StringTools.startsWith(tag, "svg:") ? tag.substr(4) : tag;

	// a style object or string as CSS declarations
	public static function style(v:Dynamic):String {
		if (v == null) return "";
		if (Std.isOfType(v, String)) return v;
		var b = new StringBuf();
		for (f in Reflect.fields(v)) {
			var x:Dynamic = Reflect.field(v, f);
			if (x == null || x == false) continue;
			var name = cssName(f);
			if (b.length > 0) b.add(";");
			b.add(name);
			b.add(":");
			b.add(Std.isOfType(x, Float) && !UNITLESS.exists(name) && x != 0 && !StringTools.startsWith(name, "--") ? x + "px" : Std.string(x));
		}
		return b.toString();
	}

	// fontSize as font-size (custom properties, --x, and names with - kept)
	public static function cssName(f:String):String {
		if (f.indexOf("-") >= 0) return f;
		var b = new StringBuf();
		for (i in 0...f.length) {
			var c = StringTools.fastCodeAt(f, i);
			if (c >= "A".code && c <= "Z".code) {
				b.addChar("-".code);
				b.addChar(c + 32);
			} else b.addChar(c);
		}
		var s = b.toString();
		// (vendor prefixes: WebkitX as -webkit-x)
		return StringTools.startsWith(s, "webkit-") || StringTools.startsWith(s, "moz-") || StringTools.startsWith(s, "ms-") ? "-" + s : s;
	}

	// text as HTML text: &, < and > escaped
	public static function escapeText(s:String):String {
		if (s.indexOf("&") < 0 && s.indexOf("<") < 0 && s.indexOf(">") < 0) return s;
		return StringTools.replace(StringTools.replace(StringTools.replace(s, "&", "&amp;"), "<", "&lt;"), ">", "&gt;");
	}

	// text as a double-quoted attribute value: & and " escaped
	public static function escapeAttribute(s:String):String {
		if (s.indexOf("&") < 0 && s.indexOf('"') < 0) return s;
		return StringTools.replace(StringTools.replace(s, "&", "&amp;"), '"', "&quot;");
	}

	// an event attribute's DOM event: onClick click, onDoubleClick dblclick,
	// on:my-event my-event
	public static function eventName(name:String):String {
		if (StringTools.startsWith(name, "on:")) return name.substr(3);
		var e = name.substr(2).toLowerCase();
		return e == "doubleclick" ? "dblclick" : e;
	}
}
