package helder.engine.ui.box;

import helder.engine.canvas.Canvas;
import helder.engine.canvas.Painter;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

// A replaced content in a document: laid out at its natural size, drawn by
// its paint into its content box, laid out again when resized
function tests() {
	describe("ReplacedContent", () -> {
		test("its natural size, its paint, resized", () -> {
			var doc = Dom.parse('<!doctype html><body style="margin:0"><div id=a style="padding:2px"></div></body>');
			var el = doc.getElementById("a"), c = new Square();
			c.resize(40, 20);
			ReplacedContent.set(el, c);
			var view = DocumentView.html(doc);
			view.layout(200, 100);
			view.paint(new Canvas(200, 100));
			equals(c.drawn, "2 2 40 20");
			view.watch();
			c.resize(60, 30);
			view.update();
			view.paint(new Canvas(200, 100));
			equals(c.drawn, "2 2 60 30");
		});
	});
}

private class Square extends ReplacedContent {
	public var drawn = "";

	public function new() {}

	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float)
		drawn = '$x $y $w $h';
}
