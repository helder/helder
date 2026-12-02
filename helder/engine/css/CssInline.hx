package helder.engine.css;

import helder.engine.css.CssSheet.CssDeclared;

// Style attributes' declarations by their text: those compiled at build
// time (markup's literal style="...", HtmlRenderer.styleOf: CssTheme's
// sheets) remembered when an element is given one; any other text parsed
// only where a parser is linked (parsing, by use: a style made when the
// program runs), else none. CssCascade.themed's style attributes.
class CssInline {
	static final known = new Map<String, Array<CssDeclared>>();
	// (literals' sheets encoded (CssSheetData), decoded when a cascade first reads them)
	static final encoded = new Map<String, String>();
	static var parser:Null<String->Array<CssDeclared>> = null;

	// a literal's declarations, compiled (its sheet: one rule)
	public static function remember(text:String, sheet:CssSheet) {
		if (known.exists(text)) return;
		for (r in sheet.rules) switch r {
			case Style(_, declarations):
				known.set(text, declarations);
				return;
			case _:
		}
		known.set(text, []);
	}

	// a literal's sheet encoded, read when a cascade asks for its declarations
	public static function compiled(text:String, data:String)
		if (!known.exists(text)) encoded.set(text, data);

	// a style attribute's declarations: compiled, else parsed where a parser is linked
	public static function declarations(text:String):Array<CssDeclared> {
		var d = known.get(text);
		if (d != null) return d;
		var e = encoded.get(text);
		if (e != null) {
			remember(text, CssSheetData.decode(e));
			return known.get(text);
		}
		return parser == null ? [] : parser(text);
	}

	// style attributes made when the program runs read too: the parser linked
	public static function parsing()
		parser ??= CssSheet.attribute;
}
