package helder.dom;

// What shows a document tells its script (the window's Page): where a
// node's boxes are, in the viewport's coordinates, and the viewport's
// size, scale and colour scheme (getBoundingClientRect, ResizeObserver,
// IntersectionObserver, matchMedia). Set on Document.layout.
interface DocumentLayout {
	// a node's boxes' border boxes as [x, y, width, height] each (none: not rendered)
	function rects(node:Node):Array<Array<Float>>;
	// an element's computed value of a property, as CSS writes it (null: not styled)
	function computed(el:Element, property:String):Null<String>;
	function viewport():{width:Float, height:Float, scale:Float, dark:Bool};
}
