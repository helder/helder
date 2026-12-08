package helder.engine.dom;

// What shows a document tells its script (the window's Page): where a
// node's boxes are, in the viewport's coordinates, the viewport's size,
// scale and colour scheme (getBoundingClientRect, the observers,
// matchMedia, getComputedStyle), the system clipboard's text
// (navigator.clipboard). Set on Document.host.
interface DocumentHost {
	// a node's boxes' border boxes as [x, y, width, height] each (none: not rendered)
	function rects(node:Node):Array<Array<Float>>;
	// what changed since the last layout laid out now: what a script's geometry reads first (CSSOM View's, sizes it
	// set or inserted a moment ago)
	function flush():Void;
	// an element's layout, transforms and scrolling aside: its border box x, y, width, height in the document (its
	// boxes' union), its borders' top, right, bottom, left, its content box's width and height (null: not rendered)
	function layout(el:Element):Null<Array<Float>>;
	// a scroll container's, or any box's (el null: the viewport's): its padding box's width and height, its content's
	// extent, its offsets now, whether it scrolls (1; null: not rendered)
	function scrollArea(el:Null<Element>):Null<Array<Float>>;
	// what a range covers, in the viewport (its text's rectangles a line each, the boxes of an element selected whole)
	function rangeRects(range:Range):Array<Array<Float>>;
	// the text position at a point of the viewport (null: none near)
	function caretAt(x:Float, y:Float):Null<{node:Node, offset:Int, rect:Array<Float>}>;
	// it scrolled to x, y, within its extent (smooth: glided); its scroll event at the next frame
	function scrollTo(el:Null<Element>, x:Float, y:Float, smooth:Bool):Void;
	// an element's computed value of a property, as CSS writes it (null: not styled)
	function computed(el:Element, property:String):Null<String>;
	// (prefs: the device's input and the system's settings, null a printed page's)
	function viewport():{width:Float, height:Float, scale:Float, dark:Bool, ?prefs:helder.engine.css.CssMedia.CssMediaPrefs, ?scrollX:Float, ?scrollY:Float, ?gutter:Float};
	// the clipboard's text written, and read (null: none; the answer may come later)
	function writeText(text:String):Void;
	function readText(answer:Null<String>->Void):Void;
	// el brought into view in the scrollers around it (CSSOM View's scrollIntoView: block and inline "start",
	// "center", "end" or "nearest"; smooth: glided)
	function scrollIntoView(el:Element, block:String, across:String, smooth:Bool):Void;
	// a script's navigation to url (Location's: href set, assign, replace; reload its own URL; source: link element if any)
	function navigate(url:String, ?source:Element):Void;
	// whether el is being rendered (a focusable area's condition): its boxes, or a layout not yet made since it changed
	function rendered(el:Element):Bool;
	// the focus moved (Document.moveFocus), before its events: what shows it focuses its field
	function focusMoved(was:Null<Element>, now:Null<Element>, visible:Bool):Void;
	// the document's selection set (Selection's): what shows it shows it (none: anchor null)
	function selectionChanged(anchor:Null<Node>, anchorOffset:Int, focus:Null<Node>, focusOffset:Int):Void;
	// the elements at a point of the viewport, topmost first (elementsFromPoint: the one hit, then its ancestors)
	function elementsAt(x:Float, y:Float):Array<Element>;
	// a canvas element drawn on (once until it is shown again: its drawn flag cleared then)
	function canvasDrawn(el:Element):Void;
	// (called after each layout or restyle: what reads the layout, ResizeObserver's observations)
	var laidOut:Null<() -> Void>;
	// (called when what media queries match changed without a resize: matchMedia's change events)
	var mediaChanged:Null<() -> Void>;
}
