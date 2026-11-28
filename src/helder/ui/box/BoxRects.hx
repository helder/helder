package helder.ui.box;

// A painter that draws a box's border as one primitive: a ring of one
// colour, every side solid, its corners round (each x as its y): a GPU's
// rounded rectangle (UiPainter's), not a path of arcs made only to be read
// back as one. False: not drawn, the path then.
interface BoxRects {
	function ring(x:Float, y:Float, w:Float, h:Float, widths:Array<Float>, color:Int, radii:Null<Array<Float>>):Bool;
}
