package helder.ui;

import helder.dom.Element;

// An element's look where its window's styles are compiled (CompiledStyles):
// its tag's defaults, then its CSS modules' classes' Styles in the modules'
// order, then its literal style attribute's, all compiled at build time
// (CssModule.load, HtmlRenderer.styleOf). Anything else opens the world
// (HtmlOpen), so a class or a style text not known here adds nothing.
#if !macro
class HtmlStyles {
	static final classes = new Map<String, {style:Style, order:Int}>();
	static final literals = new Map<String, Style>();
	static var count = 0;

	// a module's classes (their names as the class attribute has them) and their Styles
	public static function module(names:Array<String>, styles:Array<Style>) {
		for (k in 0...names.length)
			if (!classes.exists(names[k])) classes.set(names[k], {style: styles[k], order: count++});
		made.clear();
	}

	// a literal style attribute's Style
	public static function literal(text:String, style:Style) {
		if (literals.exists(text)) return;
		literals.set(text, style);
		made.clear();
	}

	// (each by its tag, class and style attributes)
	static final made = new Map<String, Style>();

	public static function of(el:Element):Style {
		var c = el.getAttribute("class"), t = el.getAttribute("style"), hidden = el.hasAttribute("hidden");
		var key = el.localName + "|" + c + "|" + t + (hidden ? "|h" : "");
		var known = made.get(key);
		if (known != null) return known;
		var s = make(el.localName, c, t, hidden);
		made.set(key, s);
		return s;
	}

	static function make(name:String, c:Null<String>, t:Null<String>, hidden:Bool):Style {
		var s = tag(name);
		if (hidden) return s.over(HIDDEN.props);
		if (c != null && c != "") {
			var found = [for (name in c.split(" ")) if (classes.exists(name)) classes.get(name)];
			found.sort((a, b) -> a.order - b.order);
			for (m in found) s = s.over(m.style.props);
		}
		if (t != null) {
			var l = literals.get(t);
			if (l != null) s = s.over(l.props);
		}
		return s;
	}

	// whether a tag is a phrasing element's: inline where nothing gives it a display
	public static function phrasing(name:String):Bool
		return tag(name) == Style.none || name == "b" || name == "strong" || name == "i" || name == "em" || name == "cite" || name == "var";

	// (HTML's user agent defaults, as styles hold them)
	static function tag(name:String):Style
		return switch name {
			case "body": BODY;
			case "button": BUTTON;
			case "h1": H1;
			case "h2": H2;
			case "h3": H3;
			case "h4" | "h5" | "h6": H4;
			case "p" | "ul" | "ol" | "blockquote" | "pre" | "figure" | "dl": SPACED;
			case "b" | "strong": BOLD;
			case "i" | "em" | "cite" | "var": ITALIC;
			case "span" | "a" | "code" | "small" | "label" | "abbr" | "q" | "s" | "u" | "mark" | "sub" | "sup" | "kbd" | "time" | "br" | "bdi" | "bdo"
				| "data" | "del" | "ins" | "samp" | "dfn":
				Style.none;
			case _: BLOCK;
		}

	static final BLOCK = Style.of({display: Block});
	static final HIDDEN = Style.of({display: None});
	static final BODY = Style.of({display: Block, margin: 8});
	static final SPACED = Style.of({display: Block, margin: [16, 0]});
	static final BOLD = Style.of({fontWeight: 700});
	static final ITALIC = Style.of({fontStyle: Italic});
	static final BUTTON = Style.of({
		display: Block,
		padding: [1, 6],
		borderWidth: 1,
		borderColor: 0xFF767676,
		borderRadius: 3,
		background: 0xFFEFEFEF,
		fontSize: 13.33,
		fontFamily: "sans-serif"
	});
	static final H1 = Style.of({display: Block, fontSize: 32, fontWeight: 700, margin: [21.44, 0]});
	static final H2 = Style.of({display: Block, fontSize: 24, fontWeight: 700, margin: [19.92, 0]});
	static final H3 = Style.of({display: Block, fontSize: 18.72, fontWeight: 700, margin: [18.72, 0]});
	static final H4 = Style.of({display: Block, fontWeight: 700, margin: [21.28, 0]});
}
#end
