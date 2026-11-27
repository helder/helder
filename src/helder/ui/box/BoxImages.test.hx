package helder.ui.box;

import haxe.io.Bytes;
import helder.canvas.Canvas;
import helder.dom.Dom;
import helder.test.Test;

// SVG in documents: an <img>'s, a background's and inline <svg>, sized by
// their natural width, height and ratio, drawn as paths (a PDF's vectors),
// an inline one's paint the cascade's (sheets over presentation attributes,
// currentcolor the element's color).
function tests() {
	describe("SVG in documents", () -> {
		test("inline svg: its size, a sheet's fill over a presentation attribute, currentcolor", () -> {
			var c = draw('<style>.a { fill: rgb(0, 0, 255) }</style><div style="color: rgb(0, 128, 0)"><svg width="40" height="20">'
				+ '<rect class="a" fill="red" width="20" height="20"/><rect x="20" fill="currentColor" width="20" height="20"/></svg></div>');
			equals([at(c, 10, 10), at(c, 30, 10), at(c, 45, 10)], [0x0000FFFF, 0x008000FF, 0xFFFFFFFF]);
		});
		test("an img of a data: URL's SVG at its natural size, its own colours", () -> {
			var c = draw('<img src="data:image/svg+xml,' + StringTools.urlEncode('<svg xmlns="http://www.w3.org/2000/svg" width="30" height="10"><rect width="30" height="10" fill="currentColor"/></svg>') + '" style="display: block">');
			equals([at(c, 25, 5), at(c, 35, 5), at(c, 5, 15)], [0x000000FF, 0xFFFFFFFF, 0xFFFFFFFF]);
		});
		test("a ratio alone: the available width, the height by the ratio", () -> {
			var v = view('<div style="width: 40px"><img id=i style="display: block" src="data:image/svg+xml,' + StringTools.urlEncode('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 1"/>') + '"></div>');
			equals(size(v, "i"), [40.0, 20]);
		});
		test("a background's SVG tiled", () -> {
			var svg = StringTools.urlEncode('<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="5" height="10" fill="#f00"/></svg>');
			var c = draw('<div style="width: 40px; height: 10px; background: url(&quot;data:image/svg+xml,$svg&quot;)"></div>');
			equals([at(c, 2, 5), at(c, 7, 5), at(c, 12, 5), at(c, 17, 5)], [0xFF0000FF, 0xFFFFFFFF, 0xFF0000FF, 0xFFFFFFFF]);
		});
		test("in a PDF: paths, no image", () -> {
			var pdf = PagedView.toPdf('<!doctype html><style>@page { size: 40px 40px; margin: 0 } body { margin: 0 }</style><svg width="40" height="40"><circle cx="20" cy="20" r="20" fill="red"/></svg>');
			equals(pdf.toString().indexOf("/Subtype /Image") < 0, true);
			// (the page read back at 96 dpi: the circle's middle red, its corner not)
			var b = helder.pdf.Pdf.render(helder.pdf.Pdf.open(pdf), 0, 4 / 3), px = b.straight();
			inline function rgba(x:Int, y:Int):Int
				return px.getInt32((y * b.width + x) * 4);
			equals([rgba(20, 20) & 0xFFFFFF, rgba(1, 1) & 0xFFFFFF], [0x0000FF, 0xFFFFFF]);
		});
		// (Ahem's glyphs: squares of the size, 0.8 of it above the baseline)
		test("text: at its x and y, a list of x per character, text-anchor, dominant-baseline", () -> {
			var c = text('<text x="10" y="16" font-family="Ahem" font-size="10">AB</text>');
			equals([at(c, 15, 12), at(c, 25, 12), at(c, 35, 12), at(c, 15, 6)], [BLACK, BLACK, WHITE, WHITE]);
			var c = text('<text x="10 40" y="16" font-family="Ahem" font-size="10">AB</text>');
			equals([at(c, 15, 12), at(c, 25, 12), at(c, 45, 12)], [BLACK, WHITE, BLACK]);
			var c = text('<text x="50" y="16" text-anchor="middle" font-family="Ahem" font-size="10">AB</text>');
			equals([at(c, 38, 12), at(c, 42, 12), at(c, 58, 12), at(c, 62, 12)], [WHITE, BLACK, BLACK, WHITE]);
			// (central: the em box's middle on y, 3 below the baseline's y)
			var c = text('<text x="10" y="10" dominant-baseline="central" font-family="Ahem" font-size="10">A</text>');
			equals([at(c, 15, 6), at(c, 15, 14), at(c, 15, 4), at(c, 15, 16)], [BLACK, BLACK, WHITE, WHITE]);
		});
		test("text: a tspan's dx and dy, a sheet's fill", () -> {
			var c = text('<text x="10" y="16" font-family="Ahem" font-size="10">A<tspan class=b dx="10" dy="-6">B</tspan></text>', '.b { fill: rgb(0, 0, 255) }');
			equals([at(c, 15, 12), at(c, 25, 12), at(c, 35, 6), at(c, 35, 12)], [BLACK, WHITE, 0x0000FFFF, WHITE]);
		});
		test("text in a PDF: as text", () -> {
			var pdf = PagedView.toPdf('<!doctype html><svg width="200" height="40"><text x="10" y="20" font-family="Ahem" font-size="10">Hello</text></svg>', {fonts: ahem()});
			equals(StringTools.trim(helder.pdf.Pdf.text(helder.pdf.Pdf.open(pdf).pages[0])), "Hello");
		});
	});
}

private final BLACK = 0x000000FF;
private final WHITE = 0xFFFFFFFF;

// (an inline svg of 100 by 30 with the text, in Ahem)
private function text(markup:String, ?css:String):Canvas {
	var c = new Canvas(100, 30);
	var doc = Dom.parse('<!doctype html><style>body { margin: 0 } ${css ?? ""}</style><svg width="100" height="30" style="display: block">$markup</svg>');
	DocumentView.render(doc, 100, c, {fonts: ahem()});
	return c;
}

private function ahem():FontMatch {
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	return f;
}

private function view(body:String):DocumentView {
	var v = new DocumentView(Dom.parse('<!doctype html><style>body { margin: 0 }</style>' + body));
	v.layout(50, 50);
	return v;
}

private function size(v:DocumentView, id:String):Array<Float> {
	var el = v.document.getElementById(id), f = v.fragments;
	for (k in 0...f.count) if (f.kind(k) == Fragments.BOX && f.box(k).node == el) return [f.width(k), f.height(k)];
	return [];
}

private function draw(body:String):Canvas {
	var c = new Canvas(50, 50);
	DocumentView.render(Dom.parse('<!doctype html><style>body { margin: 0 }</style>' + body), 50, c);
	return c;
}

// (a pixel as 0xRRGGBBAA)
private function at(c:Canvas, x:Int, y:Int):Int {
	var b = Bytes.alloc(4);
	c.readPixels(b, x, y, 1, 1);
	return (b.get(0) << 24) | (b.get(1) << 16) | (b.get(2) << 8) | b.get(3);
}
