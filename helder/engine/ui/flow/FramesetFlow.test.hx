package helder.engine.ui.flow;

import helder.engine.css.CssCascade;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.ui.box.BoxTree;
import helder.engine.ui.box.FontMatch;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.flow.FramesetFlow.FrameTrack;
import helder.tools.test.Gen;
import helder.tools.test.Test;

function tests() {
	describe("FramesetFlow", () -> {
		test("nested framesets: rows and cols with default 6px borders fill the viewport", () -> {
			var v = frameset('<html><frameset id=outer rows="70,*">'
				+ '<frameset id=inner cols="100,*"><frame id=corner><frame id=top></frameset>'
				+ '<frame id=main><noframes><p id=nf>fallback</p></noframes></frameset></html>', 1280, 713);
			equals(rect(v, "outer"), [0.0, 0, 1280, 713]);
			equals(rect(v, "inner"), [0.0, 0, 1280, 70]);
			equals(rect(v, "corner"), [0.0, 0, 100, 70]);
			equals(rect(v, "top"), [106.0, 0, 1174, 70]);
			equals(rect(v, "main"), [0.0, 76, 1280, 637]);
			equals(rect(v, "nf"), []);
		});

		test("nested cols then rows and percentages with shares", () -> {
			var v = frameset('<html><frameset cols="100,*">'
				+ '<frameset rows="70,*"><frame id=corner><frame id=left></frameset>'
				+ '<frame id=main></frameset></html>', 1280, 713);
			equals(rect(v, "corner"), [0.0, 0, 100, 70]);
			equals(rect(v, "left"), [0.0, 76, 100, 637]);
			equals(rect(v, "main"), [106.0, 0, 1174, 713]);

			var p = frameset('<html><frameset border="0" cols="25%,*,2*"><frame id=a><frame id=b><frame id=c></frameset></html>', 800, 400);
			equals(rect(p, "a"), [0.0, 0, 200, 400]);
			equals(rect(p, "b"), [200.0, 0, 200, 400]);
			equals(rect(p, "c"), [400.0, 0, 400, 400]);
		});

		test("border and frameborder attributes", () -> {
			var zero = frameset('<html><frameset frameborder="0" cols="100,*"><frame id=a><frame id=b></frameset></html>', 500, 300);
			equals(rect(zero, "a"), [0.0, 0, 100, 300]);
			equals(rect(zero, "b"), [100.0, 0, 400, 300]);

			var wide = frameset('<html><frameset border="10" rows="50,*"><frame id=a><frame id=b></frameset></html>', 500, 300);
			equals(rect(wide, "a"), [0.0, 0, 500, 50]);
			equals(rect(wide, "b"), [0.0, 60, 500, 240]);

			// (<frame frameborder="0"> does not collapse the parent frameset's 6px border)
			var childNo = frameset('<html><frameset cols="100,*"><frame id=a frameborder="0"><frame id=b frameborder="0"></frameset></html>', 500, 300);
			equals(rect(childNo, "b"), [106.0, 0, 394, 300]);
		});

		test("frame marginwidth and marginheight apply to child body", () -> {
			var doc = Dom.parse('<!doctype html><body><div id=x style="height:10px"></div></body>');
			doc.frameMarginWidth = "0";
			doc.frameMarginHeight = "0";
			var v = new Laid(doc, 400, 300);
			equals(rect(v, "x"), [0.0, 0, 400, 10]);

			var doc2 = Dom.parse('<!doctype html><body><div id=x style="height:10px"></div></body>');
			doc2.frameMarginWidth = "12";
			doc2.frameMarginHeight = "5";
			var v2 = new Laid(doc2, 400, 300);
			equals(rect(v2, "x"), [12.0, 5, 376, 10]);
		});

		test("ReplacedContent re-attach after quiet clear still notifies", () -> {
			var doc = Dom.parse('<!doctype html><iframe id=f></iframe>');
			var el = doc.getElementById("f");
			var c1 = new DummyReplaced();
			var c2 = new DummyReplaced();
			ReplacedContent.set(el, c1);
			var a1 = el.getAttribute("helder-replaced");
			ReplacedContent.quiet = true;
			ReplacedContent.set(el, null);
			ReplacedContent.quiet = false;
			ReplacedContent.set(el, c2);
			equals(el.getAttribute("helder-replaced") != a1, true);
			equals(ReplacedContent.of(el), c2);
		});

		test("distribute sums to available space and is non-negative", () -> property(TRACK_CASES, tc -> {
			var border = tc.border * 1.0;
			var total = tc.avail * 1.0;
			var sizes = FramesetFlow.distribute(tc.tracks, total, border);
			equals(sizes.length, tc.tracks.length);
			var sum = 0.0;
			for (s in sizes) {
				if (s < 0) fail('negative track size $s');
				sum += s;
			}
			var expected = Math.max(0.0, total - (tc.tracks.length - 1) * border);
			equals(sum, expected);
		}, {cases: 200}));
	});
}

private class DummyReplaced extends ReplacedContent {
	public function new() {}
	public function paint(p:helder.engine.canvas.Painter, x:Float, y:Float, w:Float, h:Float):Void {}
}

private final TRACK_CASES:Gen<{tracks:Array<FrameTrack>, avail:Int, border:Int}> = c -> {
	tracks: c.draw(array(c2 -> {
		var k = c2.draw(int(0, 2));
		return switch k {
			case 0: ({kind: 0, value: c2.draw(int(0, 600))} : FrameTrack);
			case 1: ({kind: 1, value: c2.draw(int(0, 120))} : FrameTrack);
			case _: ({kind: 2, value: c2.draw(int(0, 5))} : FrameTrack);
		};
	}, 1, 6)),
	avail: c.draw(int(0, 2000)),
	border: c.draw(pick([0, 2, 6, 10]))
};

private class Laid {
	public final document:helder.engine.dom.Document;
	public final fragments = new Fragments();
	final tree:BoxTree;
	final fonts = new FontMatch();

	public function new(doc:helder.engine.dom.Document, w:Float, h:Float) {
		document = doc;
		tree = BoxTree.build(doc, CssCascade.styles(doc, {media: {type: "screen", width: w, height: h}, hints: true}),
			{contexts: Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s)});
		tree.root.context.layout(tree.root, new Space(fragments, fonts, w, h));
	}
}

private function frameset(html:String, w:Float, h:Float):Laid {
	return new Laid(Dom.parse(html), w, h);
}

private function rect(v:Laid, id:String):Array<Float> {
	var el:Element = v.document.getElementById(id);
	if (el == null) return [];
	var f = v.fragments;
	var k = f.count;
	while (k-- > 0)
		if (f.kind(k) == Fragments.BOX && BoxTree.nodeOf(f.box(k)) == el && f.parent(k) >= 0) {
			var at = f.absolute(k);
			return [at.x, at.y, f.width(k), f.height(k)];
		}
	return [];
}
