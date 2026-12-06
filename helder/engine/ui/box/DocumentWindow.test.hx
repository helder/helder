package helder.engine.ui.box;

import helder.engine.canvas.Path;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Test;

// A document in a window: a resize laid out from the layout cache as a
// fresh layout lays it out, what a media query or a viewport unit reads
// restyled, scroll containers' content moved at paint and hit
// testing; UiPainter's shapes (a rectangle, a rounded one, a ring) told
// from other paths.
function tests() {
	describe("DocumentView in a window", () -> {
		test("a resize lays out from the cache as afresh", () -> {
			var html = '<style>body { font: 10px/1.2 Ahem } .f { display: flex; gap: 4px } .f > div { flex: 1 }</style><p>one two three four five six seven</p><div class=f><div>a b c</div><div>d e f g h</div></div><table border=1><tr><td>x y</td><td>zz</td></tr></table>';
			var v = live(html);
			v.layout(180, 200);
			v.layout(260, 200);
			v.layout(180, 200);
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			fresh.layout(180, 200);
			equals(geometry(v), geometry(fresh));
		});
		test("absolutely positioned boxes laid out again from the cache: placed once, as afresh", () -> {
			// (one in a positioned span's, one leaving a table for the root's: the table reused with it)
			var html = '<style>body { margin: 0; font: 10px/1 Ahem } .r { position: relative } .a { position: absolute; left: 2px; top: 10px }</style><div id=t>ab</div><p><span class=r>x<span class=a>n</span></span></p><table id=g><tr><td>c<a class=a>#</a></td></tr></table>';
			var v = live(html);
			v.watch();
			var wrapper = v.boxesOf(el(v, "g")).filter(b -> b.kind == TableWrapper)[0], table = v.fragmentOf(wrapper);
			for (text in ["ab cd", "ab", "ab cd ef"]) {
				(cast el(v, "t").firstChild : helder.engine.dom.Text).data = text;
				v.update();
				v.layout(300, 200);
			}
			equals(v.fragmentOf(wrapper), table);
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + StringTools.replace(html, ">ab<", ">ab cd ef<")), {fonts: ahem()});
			fresh.layout(300, 200);
			equals(geometry(v), geometry(fresh));
		});
		test("media queries and viewport units restyle on a resize, the styles kept", () -> {
			var v = live('<style>@media (min-width: 250px) { p { color: #f00 } }</style><p id=p>x</p>');
			var s = v.styles;
			v.layout(320, 200);
			equals(v.boxesOf(el(v, "p"))[0].style.text.colour, 0xFFFF0000);
			v.layout(200, 200);
			equals(v.styles == s, true);
			equals(v.boxesOf(el(v, "p"))[0].style.text.colour, 0xFF000000);
			var w = live('<style>body { margin: 0 } p { width: 50vw }</style><p id=p>x</p>');
			w.layout(320, 200);
			equals(w.fragments.width(w.fragmentOf(w.boxesOf(el(w, "p"))[0])), 160.0);
		});
		test("a resize a viewport unit restyles keeps the restyle tracker; a query flipped makes another", () -> @:privateAccess {
			var v = live('<style>p { width: 50vw } @media (min-width: 250px) { p { color: #f00 } }</style><p id=p>x</p>');
			v.watch();
			var c = v.changes;
			v.layout(310, 200);
			var kept = v.changes == c;
			v.layout(200, 200);
			equals([kept, v.changes == c], [true, false]);
		});
		test("a scroll container scrolls its content, painted and hit", () -> {
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem } #s { overflow: auto; height: 20px; width: 50px } p { margin: 0; height: 10px }</style><div id=s><p id=a style="background:#f00">a</p><p id=b style="background:#0f0">b</p><p id=c style="background:#00f">c</p></div>');
			equals(v.scrollBy(5, 5, 0, 15), el(v, "s"));
			// (no further than its content's end)
			equals(v.scrolls.get(el(v, "s")), [0.0, 10]);
			equals(v.scrollBy(5, 5, 0, 15), null);
			equals(v.hit(5, 5).node, el(v, "b").firstChild);
			var c = new helder.engine.canvas.Canvas(50, 30);
			v.paint(c);
			equals([px(c, 40, 5), px(c, 40, 15), px(c, 40, 25)], [0x00FF00FF, 0x0000FFFF, 0xFFFFFFFF]);
		});
		test("what scrolls is bounded by its scroller's clip, for culling and hit testing", () -> {
			var rows = [for (i in 0...200) '<p style="height: 10px">$i</p>'].join("");
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem } #s { overflow: auto; height: 40px } p { margin: 0 }</style><div id=s>$rows</div><p id=after>z</p>');
			var r = v.order.chunks(), k = 0, tallest = 0.0;
			while (k < r.length) {
				tallest = Math.max(tallest, r[k + 3] - r[k + 1]);
				k += 4;
			}
			// (the 2,000 px the scroller holds, never seen past its 40)
			equals(tallest < 100, true);
			equals(v.hit(5, 45).node, el(v, "after").firstChild);
			v.scrollBy(5, 5, 0, 1000);
			equals(v.hit(5, 5).node.textContent, "100");
		});
		test("backgrounds of an image and of gradients, at two widths: drawn as images, none drawn on the CPU", () -> {
			var v = live('<style>body { margin: 0 } div { height: 40px }</style><div style="background: linear-gradient(90deg, red, blue)"></div>'
				+ '<div style="background: linear-gradient(red, blue) no-repeat"></div><div style="background: url(data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==) 0 0 / cover"></div>');
			var c = new Recording(), p = new UiPainter(c, 300, 200);
			for (w in [300, 280]) {
				v.layout(w, 200);
				p.begin(c, w, 200, 2, 0, 0, w, 200);
				v.paint(p);
				p.end();
			}
			equals([p.rasters, c.calls.filter(k -> k == "image").length], [0, 6]);
		});
		test("UiPainter's shapes", () -> {
			var c = new Recording();
			var p = new UiPainter(c, 100, 100);
			p.begin(c, 100, 100, 1, 0, 0, 100, 100);
			var r = new Path();
			r.rect(1, 2, 30, 40);
			p.fill(r, helder.engine.canvas.Paint.solid(0xFF112233));
			var rr = new Path();
			rr.roundRect(0, 0, 20, 10, 4);
			p.fill(rr, helder.engine.canvas.Paint.solid(0xFF112233));
			var ring = new Path();
			ring.rect(0, 0, 20, 20);
			ring.rect(2, 1, 16, 16);
			p.fill(ring, helder.engine.canvas.Paint.solid(0xFF112233), true);
			var tri = new Path();
			tri.moveTo(0, 0);
			tri.lineTo(10, 0);
			tri.lineTo(0, 10);
			tri.close();
			p.fill(tri, helder.engine.canvas.Paint.solid(0xFF112233));
			// (a list marker's circle stroked: a ring; a dotted line's squares: rects)
			var circle = new Path();
			circle.ellipse(5, 5, 4, 4, 0, 0, 2 * Math.PI);
			p.stroke(circle, new helder.engine.canvas.Stroke(1), helder.engine.canvas.Paint.solid(0xFF112233));
			var dots = new Path();
			dots.rect(0, 0, 2, 2);
			dots.rect(4, 0, 2, 2);
			p.fill(dots, helder.engine.canvas.Paint.solid(0xFF112233));
			p.end();
			equals(c.calls, ["rect 1 2 30 40 r0", "rect 0 0 20 10 r4", "ring 0 0 20 20 1,2,3,2", "image", "border 0.5 0.5 9 9 r4.5 w1", "rect 0 0 2 2 r0", "rect 4 0 2 2 r0"]);
		});
		test("UiPainter reuses gradient rasters across scroll positions and >16 repeating gradients", () -> {
			var divs = new StringBuf();
			for (i in 0...24) divs.add('<div style="width:120px;height:60px;background:radial-gradient(circle, rgb($i, 100, 200), transparent) 0 0 / 40px 40px"></div>');
			var v = live('<style>body { margin: 0 }</style><body>${divs.toString()}</body>');
			var rec = new Recording(), p = new UiPainter(rec, 300, 200);
			p.begin(rec, 300, 200, 1, 0, 0, 300, 2000);
			v.paint(p, [0, 0, 300, 2000]);
			p.end();
			equals(p.rasters, 24);
			// Second paint at a shifted viewport (scrolling): all 24 repeating radial gradients hit cache (0 new rasters)
			p.begin(rec, 300, 200, 1, 0, 10, 300, 1990);
			v.paint(p, [0, 10, 300, 1990]);
			p.end();
			equals(p.rasters, 0);
		});
	});
}

private function live(body:String):DocumentView {
	var v = DocumentView.html(Dom.parse('<!doctype html>' + body), {fonts: ahem()});
	v.layout(300, 200);
	return v;
}

private function el(v:DocumentView, id:String):Element
	return v.document.getElementById(id);

// (every box fragment's place and size, in the tree's order of its fragments)
private function geometry(v:DocumentView):String {
	var f = v.fragments, out = [];
	function walk(id:Int, x:Float, y:Float) {
		var ax = x + f.x(id), ay = y + f.y(id);
		var b = f.box(id);
		if (f.kind(id) != Fragments.LINE) out.push('${BoxTree.nodeOf(b) == null ? "-" : BoxTree.nodeOf(b).nodeName} $ax,$ay ${f.width(id)}x${f.height(id)}');
		var c = f.first(id);
		while (c >= 0) {
			walk(c, ax, ay);
			c = f.next(c);
		}
	}
	walk(v.root, 0, 0);
	return out.join("\n");
}

private function ahem():FontMatch {
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	return f;
}

// (a canvas writing down its rectangles and images)
private class Recording implements helder.engine.ui.Canvas {
	public final calls:Array<String> = [];

	public function new() {}

	public function translate(dx:Float, dy:Float) {}

	public function pushClip(x:Float, y:Float, w:Float, h:Float, radius:Float, ?corners:helder.engine.ui.Corners) {}

	public function popClip() {}

	public function pushOpacity(alpha:Float) {}

	public function pushGroup(alpha:Float, x:Float, y:Float, w:Float, h:Float) {}

	public function popOpacity() {}

	public function pushTransform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {}

	public function popTransform() {}

	public function rect(x:Float, y:Float, w:Float, h:Float, radius:Float, fill:helder.core.Color, borderWidth:Float, border:helder.core.Color,
			?corners:helder.engine.ui.Corners, ?sides:helder.core.geom.Edges, style:helder.engine.ui.BorderStyle = Solid) {
		if (sides != null) calls.push('ring $x $y $w $h ${sides.top},${sides.right},${sides.bottom},${sides.left}');
		else if (borderWidth > 0) calls.push('border $x $y $w $h r$radius w$borderWidth');
		else calls.push('rect $x $y $w $h r$radius');
	}

	public function shadow(x:Float, y:Float, w:Float, h:Float, radius:Float, color:helder.core.Color, blur:Float, ?corners:helder.engine.ui.Corners,
		?offset:Array<Float>) {}

	public function insetShadow(x:Float, y:Float, w:Float, h:Float, radius:Float, color:helder.core.Color, blur:Float, dx:Float, dy:Float, spread:Float,
		?corners:helder.engine.ui.Corners) {}

	public function path(p:helder.engine.ui.Path, fill:Null<helder.engine.ui.Paint>, ?stroke:helder.engine.ui.Stroke) {}

	public function image(img:helder.web.image.Image, x:Float, y:Float, w:Float, h:Float, u0:Float, v0:Float, u1:Float, v1:Float, radius:Float,
			?corners:helder.engine.ui.Corners)
		calls.push("image");

	public function text(p:helder.engine.ui.Paragraph, x:Float, y:Float, width:Float, align:helder.engine.ui.TextAlign, color:helder.core.Color,
		?colors:Array<helder.core.Color>) {}

	public function textShadow(p:helder.engine.ui.Paragraph, x:Float, y:Float, width:Float, align:helder.engine.ui.TextAlign, color:helder.core.Color, blur:Float,
		?colors:Array<helder.core.Color>) {}
}

private function px(c:helder.engine.canvas.Canvas, x:Int, y:Int):Int {
	var b = haxe.io.Bytes.alloc(4);
	c.readPixels(b, x, y, 1, 1);
	return (b.get(0) << 24) | (b.get(1) << 16) | (b.get(2) << 8) | b.get(3);
}
