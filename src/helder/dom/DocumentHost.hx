package helder.dom;

// What shows a document tells its script (the window's Page): where a
// node's boxes are, in the viewport's coordinates, the viewport's size,
// scale and colour scheme (getBoundingClientRect, the observers,
// matchMedia, getComputedStyle), the system clipboard's text
// (navigator.clipboard). Set on Document.host.
interface DocumentHost {
	// a node's boxes' border boxes as [x, y, width, height] each (none: not rendered)
	function rects(node:Node):Array<Array<Float>>;
	// an element's computed value of a property, as CSS writes it (null: not styled)
	function computed(el:Element, property:String):Null<String>;
	function viewport():{width:Float, height:Float, scale:Float, dark:Bool};
	// the clipboard's text written, and read (null: none; the answer may come later)
	function writeText(text:String):Void;
	function readText(answer:Null<String>->Void):Void;
	// el brought into view in the scrollers around it (CSSOM View's scrollIntoView: block and inline "start",
	// "center", "end" or "nearest"; smooth: glided)
	function scrollIntoView(el:Element, block:String, across:String, smooth:Bool):Void;
	// (called after each layout or restyle: what reads the layout, ResizeObserver's observations)
	var laidOut:Null<() -> Void>;
}
