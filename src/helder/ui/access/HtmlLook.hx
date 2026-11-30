package helder.ui.access;

import helder.css.CssProperty;
import helder.dom.Element;

// What HtmlAccess reads of a cascade's styles (CssLook: a CssStyles'),
// apart so a closed world's accessibility links no cascade
interface HtmlLook {
	function keyword(el:Element, property:CssProperty):Null<String>;

	// a pseudo-element's generated text ("before", "after"; "": none)
	function generated(el:Element, which:String):String;
}
