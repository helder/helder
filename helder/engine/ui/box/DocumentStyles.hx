package helder.engine.ui.box;

import helder.engine.css.CssCounting;
import helder.engine.css.CssMedia.CssMediaContext;
import helder.engine.css.CssStyles;
import helder.engine.dom.Document;
import helder.engine.dom.Element;

// Where a document's boxes get their styles (BoxTree's, BoxStyles; DocumentView's, DocumentStyles): the
// cascade's (CascadeStyles: selectors matched when the program runs), or
// styles compiled at build time (helder.engine.ui's CompiledStyles: a closed
// world, no cascade linked). A box's style is the unit: one per element
// (shared between like ones), compared by identity.
interface BoxStyles {
	// an element's box style
	function style(el:Element):BoxStyle;

	// a pseudo-element's ("before", "after", "marker", "first-line",
	// "first-letter"; null: it has none, or ::before/::after no content)
	function pseudo(el:Element, which:String):Null<BoxStyle>;

	// a keyword of a style the cascade made (list-style-type...; "": none)
	function word(s:BoxStyle, name:String):String;

	// its counters (make: the program's, CssCounters where it has lists)
	function counting(make:Null<CssStyles->CssCounting>):CssCounting;

	// whether el or what is in it reads a counter it doesn't reset (its boxes
	// not made again alone); no more than limit elements looked at
	function counted(el:Element, limit:Int):Bool;

	// a running element's name (paged media; null: none)
	function running(el:Element):Null<String>;

	// whether a rule makes cross-references (target-counter(): its counters wanted where its targets are, the
	// whole tree made at once)
	function crossReferences():Bool;

	// an inline <svg>'s picture
	function svg(el:Element):Null<helder.engine.ui.svg.Svg>;

}

// What a live view asks of them besides (DocumentView): restyles, media,
// themes, what assistive technology reads (HtmlLook).
interface DocumentStyles extends BoxStyles extends helder.engine.ui.access.HtmlLook {
	// (made for a view: its fonts' metrics, @font-face and palettes, the theme)
	function prepare(fonts:FontMatch, theme:Null<Map<String, Array<helder.core.css.CssValue>>>, font:Null<(url:String) -> Null<haxe.io.Bytes>>):Void;

	// whether the media leaves every style as it is
	function holds(media:CssMediaContext):Bool;

	// the elements another media styles otherwise (later: those to leave for
	// later, styled when asked); null: everything
	function resize(media:CssMediaContext, ?later:Element->Bool):Null<Array<Element>>;

	function updateSheets(?later:Element->Bool):Null<Array<Element>>;

	// the shadow trees changed since, their hosts and what is in them to be styled again
	function shadowed():Void;

	// the theme's tokens set: the elements styled otherwise
	function retheme(tokens:Null<Map<String, Array<helder.core.css.CssValue>>>):Array<Element>;

	// the elements to style again with el, the rules having changed
	function rematch(el:Element):Array<Element>;

	function settle():Void;

	// an element's style as last made (null: never)
	function cached(el:Element):Null<BoxStyle>;

	// styled again when next asked
	function forget(els:Array<Element>):Void;

	// what the last updateSheets put in told a tracker made before it (false: another to be made)
	function extend(tracker:DocumentRestyle):Bool;

	function drop(el:Element):Void;

	// el's style kept, but what it inherits of its parent's, old then now: where nothing it reads changed (false: dropped instead)
	function inherit(el:Element, old:BoxStyle, now:BoxStyle):Bool;

	// whether its children are styled again: what they inherit changed
	function passesDown(old:BoxStyle, now:BoxStyle):Bool;

	// what a change takes: DocumentView's NOTHING, PAINT, ORDER, LAYOUT, TREE
	function level(old:BoxStyle, now:BoxStyle):Int;

	// whether only compositor properties (opacity/transform) changed between old and now
	function compositeOnly(old:BoxStyle, now:BoxStyle):Bool;

	// whether a box's style is el's old one (or an anonymous box's of it)
	function same(box:BoxStyle, old:BoxStyle):Bool;

	// a box's style made of now: an anonymous one's kept anonymous
	function restyled(box:BoxStyle, now:BoxStyle):BoxStyle;

	// what follows the document's changes: the elements to style again
	function tracker(document:Document):DocumentRestyle;

	// (a count that changes as the rules in effect do, a resize's queries flipping some: a tracker made at another
	// stale)
	function rules():Int;

	// container queries and units (Conditional 5): whether any reads a container, its laid-out content box
	// by size from now on
	function measure(size:Element->Null<Array<Float>>):Bool;

	// the elements styled by a container that has another size since: to style again
	function requery():Array<Element>;

	// whether the restyle tracker has only single-element marks and no selector reads the `style` attribute
	function fastReady(tracker:DocumentRestyle):Bool;

	// fast-path inline style patch (transform/opacity/background-color only); null when full cascade is required
	function fastInline(el:Element, old:BoxStyle, oldAttr:String, newAttr:String):Null<BoxStyle>;

	// bitmask of properties patched by the last successful fastInline call (1=transform, 2=opacity, 4=background-color)
	function fastInlineMask():Int;
}

// The elements a document's changes style again (DocumentChanges'): the
// cascade's invalidation sets (CssRestyle), or a closed world's own rule.
interface DocumentRestyle extends helder.engine.dom.DomObserver {
	function dirty():Bool;

	// el to style again, whatever changed (what moves on the clock)
	function mark(el:Element):Void;

	function clear():Void;

	function changed():Array<Element>;
}
