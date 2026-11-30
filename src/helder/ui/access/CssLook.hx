package helder.ui.access;

import helder.css.CssProperty;
import helder.css.CssStyles;
import helder.dom.Element;

// A cascade's styles as HtmlAccess reads them
class CssLook implements HtmlLook {
	final styles:CssStyles;

	public function new(styles:CssStyles)
		this.styles = styles;

	public function keyword(el:Element, property:CssProperty):Null<String>
		return styles.computed(el).keyword(property);

	public function generated(el:Element, which:String):String {
		if (!styles.hasPseudo(el, which)) return "";
		var items = styles.computed(el, which).generated();
		if (items == null) return "";
		var s = new StringBuf();
		for (i in items) switch i {
			case Text(t): s.add(t);
			case Attribute(n): s.add(el.getAttribute(n) ?? "");
			case AttributeOr(n, f): s.add(el.getAttribute(n) ?? f);
			case _:
		}
		return s.toString();
	}
}
