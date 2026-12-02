package helder.engine.ui.box;

import helder.tools.test.Test;

function tests() {
	describe("SvgImages", () -> {
		test("a sprite many elements show as their background: drawn on the CPU once, not a path at each", () -> {
			var page = new helder.engine.ui.Page(300, 400, null, null, @:privateAccess helder.engine.ui.HtmlOpen.cascade);
			var doc = page.document, style = doc.createElement("style");
			var svg = "<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'><path d='M0 0L40 0L0 40Z' fill='red'/><circle cx='30' cy='30' r='8' fill='blue'/></svg>";
			style.textContent = 'body { margin: 0 } i { display: block; width: 20px; height: 10px; background: url("data:image/svg+xml,$svg") }';
			doc.head.append(style);
			for (k in 0...30) {
				var i = doc.createElement("i");
				i.setAttribute("style", 'background-position: -${k % 2 * 20}px -${k % 4 * 10}px');
				doc.body.append(i);
			}
			page.update();
			var made = SvgImages.made;
			page.paint(new helder.engine.ui.draw.DisplayList());
			equals([page.stats.rasters, SvgImages.made - made], [0, 1]);
			// (painted again: none drawn anew)
			page.requestFrame();
			@:privateAccess page.stale = true;
			page.paint(new helder.engine.ui.draw.DisplayList());
			equals([page.stats.rasters, SvgImages.made - made], [0, 1]);
		});
	});
}
