package helder.engine.ui.flow;

import helder.engine.canvas.Painter;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Test;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.FontMatch;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.ReplacedContent;

// Flex layout's steps on small cases (Taffy's fixtures, through the
// box-conformance lane, are its real test): growing and shrinking,
// justify-content and align-items, aspect-ratio, wrapping, a column,
// text an item.
function tests() {
	describe("FlexFlow", () -> {
		test("items grow by their factors, shrink by theirs times their bases", () -> {
			var v = view('<div style="display:flex;width:300px"><div id=a style="width:50px;flex-grow:1"></div><div id=b style="width:50px;flex-grow:3"></div></div>'
				+ '<div style="display:flex;width:100px"><div id=c style="width:100px"></div><div id=d style="width:50px;flex-shrink:2"></div></div>');
			equals([rect(v, "a")[2], rect(v, "b")[2]], [100.0, 200]);
			equals([rect(v, "c")[2], rect(v, "d")[2]], [75.0, 25]);
		});
		test("preserved white space alone makes no item; a clipping block's first line is its item's baseline", () -> {
			var v = view('<div style="display:flex;white-space:pre">\n  <div id=a style="width:20px;height:10px"></div>\n\n</div>'
				+ '<div style="display:flex;align-items:baseline;line-height:20px"><div id=b><div style="overflow:hidden">a<br>b</div></div><div id=c>a</div></div>');
			equals(rect(v, "a"), [0.0, 0, 20, 10]);
			equals(rect(v, "c")[1], rect(v, "b")[1]);
		});
		test("justify-content and align-items place items in the free space", () -> {
			var v = view('<div style="display:flex;justify-content:space-between;align-items:center;width:100px;height:50px">'
				+ '<div id=a style="width:20px;height:10px"></div><div id=b style="width:20px;height:20px"></div></div>');
			equals(rect(v, "a"), [0.0, 20, 20, 10]);
			equals(rect(v, "b"), [80.0, 15, 20, 20]);
		});
		test("aspect-ratio: a base size from a definite cross size, stretched ones' too", () -> {
			var v = view('<div style="display:flex;align-items:start;width:300px"><div id=a style="height:40px;aspect-ratio:2"></div></div>'
				+ '<div style="display:flex;height:30px"><div id=b style="aspect-ratio:2"></div></div>'
				+ '<div style="display:flex;flex-direction:column;width:100px"><div id=c style="aspect-ratio:2"></div></div>');
			equals(rect(v, "a")[2], 80.0);
			equals(rect(v, "b")[2], 60.0);
			equals(rect(v, "c"), [0.0, 70, 100, 50]);
		});
		test("wrapping: lines as items fit, a column's items stretched", () -> {
			var v = view('<div style="display:flex;flex-wrap:wrap;width:100px"><div id=a style="width:60px;height:10px"></div><div id=b style="width:60px;height:10px"></div></div>'
				+ '<div style="display:flex;flex-direction:column;width:100px"><div id=c style="height:10px"></div></div>');
			equals([rect(v, "a")[1], rect(v, "b")[1]], [0.0, 10]);
			equals(rect(v, "c")[2], 100.0);
		});
		test("text in a flex container: an anonymous item", () -> {
			var v = view('<div id=f style="display:flex;width:200px;align-items:flex-end;height:30px">abc<span id=s style="width:10px;height:10px"></span></div>');
			equals(rect(v, "s"), [30.0, 20, 10, 10]);
		});
		test("ReplacedContent with NaN natural size inside flex column item does not produce NaN layout", () -> {
			var doc = Dom.parse('<!doctype html><style>body { margin: 0; }</style><body>'
				+ '<div style="position:fixed;inset:0;display:flex;flex-direction:column;width:100%;height:100%">'
				+ '<div id=hdr style="height:40px;flex-shrink:0"></div>'
				+ '<div id=vp style="flex:1 1 auto;min-height:0"><canvas id=cv style="display:block;width:100%;height:100%"></canvas></div>'
				+ '<div id=ftr style="height:26px;flex-shrink:0"></div>'
				+ '</div>');
			ReplacedContent.set(doc.getElementById("cv"), new UnsizedReplaced());
			var v = DocumentView.html(doc);
			v.layout(800, 600);
			equals(rect(v, "hdr"), [0.0, 0, 800, 40]);
			equals(rect(v, "vp"), [0.0, 40, 800, 534]);
			equals(rect(v, "cv"), [0.0, 40, 800, 534]);
			equals(rect(v, "ftr"), [0.0, 574, 800, 26]);
		});
	});
}

private class UnsizedReplaced extends ReplacedContent {
	public function new() {}
	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float):Void {}
}

private function view(body:String):DocumentView {
	var doc = Dom.parse('<!doctype html><style>body { margin: 0; font: 10px/1 Ahem }</style><body>$body');
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	var v = DocumentView.html(doc, {fonts: f});
	v.layout(800, 600);
	return v;
}

// (an element's border box in the page: x, y, width, height)
private function rect(v:DocumentView, id:String):Array<Float> {
	var el:Element = v.document.getElementById(id);
	var f = v.fragments;
	for (k in 0...f.count) if (f.kind(k) == Fragments.BOX && helder.engine.ui.box.BoxTree.nodeOf(f.box(k)) == el && inTree(f, k, v.root)) {
		var at = f.absolute(k);
		return [at.x, at.y, f.width(k), f.height(k)];
	}
	return [];
}

private function inTree(f:Fragments, k:Int, root:Int):Bool {
	var p = k;
	while (p >= 0) {
		if (p == root) return true;
		p = f.parent(p);
	}
	return false;
}
