package helder.ui;

import helder.test.Test;

// A window's document as its root (Page): laid out at the window's size, a
// press and release a click on the element under them, Tab the focus, the
// wheel the viewport's scroll, its accessibility tree the document's
function tests() {
	describe("Page", () -> {
		test("a click, the focus, the scroll, the tree", () -> {
			// (style strings made when the program runs: the cascade's)
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			var b = doc.createElement("button");
			b.textContent = "Go";
			b.setAttribute("style", "display:block;width:80px;height:30px");
			var tall = doc.createElement("div");
			tall.setAttribute("style", "height:500px");
			doc.body.append(b, tall);
			var clicks = 0;
			b.addEventListener("click", _ -> clicks++);
			page.update();
			page.pointerDown(20, 20, 1);
			page.pointerUp(20, 20, 1);
			page.keyDown(Key.TAB, 0);
			page.wheel(50, 50, 0, 120);
			page.update();
			var t = page.accessTree();
			var names = [for (id in t.order) if (t.nodes.get(id).role == helder.ui.access.Role.Button) t.nodes.get(id).name];
			equals([Std.string(clicks), Std.string(page.focused == b), Std.string(page.scrollY), names.join(",")], ["1", "true", "120", "Go"]);
		});
	});
}
