package helder.engine.ui.access;

import helder.engine.css.CssProperty;
import helder.engine.dom.Element;

// What HtmlAccess reads of a cascade's styles (CssLook: a CssStyles'),
// apart so a closed world's accessibility links no cascade
interface HtmlLook {
	function keyword(el:Element, property:CssProperty):Null<String>;

	// a pseudo-element's generated text ("before", "after"; "": none)
	function generated(el:Element, which:String):String;
}
