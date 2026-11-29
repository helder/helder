package helder.ui.box;

import helder.dom.Dom;
import helder.test.Test;

// A long document in a scroller: its height as the scrollbar reads it, a
// frame at a time. Exact, never estimated: what is seen first, then the
// rest in one go (the height grows once), and a resize laid out whole
// before its frame (no shrinking and growing back), what was at the top
// kept there.
function tests() {
	describe("DocumentNode", () -> {
		test("a long document's height grows once loading and holds through resizes", () -> {
			var html = '<style>body { margin: 0; font: 10px/1 Ahem } section { margin: 4px 0 } @media (max-width: 110px) { p { margin: 2px 0 } }</style>'
				+ [for (i in 0...3000) '<section id=s$i><p>a$i bb cc</p><p>dd ee ff gg hh</p><p>ii</p><p>jj kk</p><p>ll</p><p>mm nn oo</p><p>pp</p><p>qq rr</p></section>'].join("");
			var ui = new Ui(new helder.story.StoryText(), 120, 200);
			var scroller = new Node("scroll");
			scroller.style = Style.of({overflow: Scroll, flexGrow: 1, minHeight: 0});
			var node = DocumentNode.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			scroller.append(node);
			ui.root.append(scroller);
			function heights(frames:Int):Array<Float>
				return [for (_ in 0...frames) {
					ui.update();
					node.height;
				}];
			function whole(width:Int):Float {
				var v = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
				v.layout(width, 200);
				return v.fragments.y(v.root) + v.fragments.height(v.root);
			}
			var load = heights(4), full = whole(120);
			equals(load[0] < full, true);
			equals(load.slice(1), [full, full, full]);
			ui.scrollTo(scroller, 0, 20000);
			ui.update();
			// (across the query and back: each width's height exact from its first frame, the block at the top kept)
			var v = node.view;
			for (width in [100, 120]) {
				var a = v.anchor(scroller.scrollY), at = a.y - scroller.scrollY;
				ui.resize(width, 200);
				equals(heights(3), [for (_ in 0...3) whole(width)]);
				equals(v.moved({box: a.box, y: 0}) - scroller.scrollY, at);
			}
		});
	});
}

private function ahem():FontMatch {
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	return f;
}
