package helder.engine.ui.flow;

import helder.engine.dom.Dom;
import helder.engine.ui.box.DocumentView;
import helder.tools.test.Test;

// Absolutely positioned boxes deep in a flex or grid container: their containing block, and their place kept as what is
// around them is laid out again from the cache
function tests() {
	describe("Positioned", () -> {
		function rects(view:DocumentView):Array<String>
			return [for (id in ["a", "b", "c", "d"]) {
				var b = view.boxesOf(view.document.getElementById(id)), f = b.length == 0 ? -1 : view.fragmentOf(b[0]);
				if (f < 0) "none" else {
					var at = view.fragments.absolute(f);
					'${at.x} ${at.y} ${view.fragments.width(f)} ${view.fragments.height(f)}';
				}
			}];

		test("a positioned flex or grid container is it, past its items; a static one gives them on, laid out again or not", () -> {
			var abs = 'style="position:absolute;right:0;bottom:0;width:50%;height:50%"', r = "position:relative;width:200px;height:100px";
			var doc = Dom.parse('<!doctype html><body style="margin:0"><div id=x style="height:10px"></div>'
				+ '<div style="$r;display:flex"><div><div><div id=a $abs></div></div></div></div>'
				+ '<div style="$r;display:grid"><div><div id=b $abs></div></div></div>'
				+ '<div style="$r"><i id=y>t</i><div><div style="display:flex"><div style="display:flex"><div><div id=c $abs></div></div></div></div></div></div>'
				+ '<div style="$r"><i id=z>t</i><div style="display:grid"><div id=d $abs></div></div></div>');
			var view = DocumentView.html(doc);
			view.layout(400, 300);
			view.watch();
			equals(rects(view), ["100 60 100 50", "100 160 100 50", "100 260 100 50", "100 360 100 50"]);
			for (id in ["y", "z"]) doc.getElementById(id).textContent = "u";
			view.update();
			equals(rects(view), ["100 60 100 50", "100 160 100 50", "100 260 100 50", "100 360 100 50"]);
			doc.getElementById("x").setAttribute("style", "height:20px");
			view.update();
			equals(rects(view), ["100 70 100 50", "100 170 100 50", "100 270 100 50", "100 370 100 50"]);
		});
	});
}
