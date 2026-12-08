package helder.engine.ui.flow;

import helder.engine.canvas.Canvas;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.ui.box.BoxPainter;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.FontMatch;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.PaintOrder;
import helder.engine.ui.box.UiPainter;
import helder.engine.ui.draw.soft.SoftCanvas;
import helder.tools.test.Test;

function tests() {
	describe("CSS Polish — Subgrid", () -> {
		test("subgrid inherits parent column tracks and gaps", () -> {
			var v = view('<div style="display:grid;grid-template-columns:60px 100px 40px;column-gap:10px;width:220px">'
				+ '<div id=sub style="display:grid;grid-column:1 / span 3;grid-template-columns:subgrid">'
				+ '<div id=a style="height:20px"></div><div id=b style="height:20px"></div><div id=c style="height:20px"></div>'
				+ '</div></div>');
			equals(rect(v, "a"), [0.0, 0, 60, 20]);
			equals(rect(v, "b"), [70.0, 0, 100, 20]);
			equals(rect(v, "c"), [180.0, 0, 40, 20]);
		});

		test("subgrid inherits parent row tracks and gaps", () -> {
			var v = view('<div style="display:grid;grid-template-columns:100px;grid-template-rows:30px 50px;row-gap:10px;width:100px">'
				+ '<div id=sub style="display:grid;grid-row:1 / span 2;grid-template-rows:subgrid">'
				+ '<div id=a></div><div id=b></div>'
				+ '</div></div>');
			equals(rect(v, "a"), [0.0, 0, 100, 30]);
			equals(rect(v, "b"), [0.0, 40, 100, 50]);
		});

		test("subgrid padding reduces outer tracks while keeping inner tracks aligned", () -> {
			var v = view('<div style="display:grid;grid-template-columns:80px 100px 80px;column-gap:10px;width:280px">'
				+ '<div id=sub style="display:grid;grid-column:1 / span 3;grid-template-columns:subgrid;padding-left:15px;padding-right:20px">'
				+ '<div id=a style="height:10px"></div><div id=b style="height:10px"></div><div id=c style="height:10px"></div>'
				+ '</div></div>');
			// Track 0 starts at padding-left (15), width 80-15=65; track 1 aligns at 80+10=90, width 100; track 2 aligns at 200, width 80-20=60
			equals(rect(v, "a"), [15.0, 0, 65, 10]);
			equals(rect(v, "b"), [90.0, 0, 100, 10]);
			equals(rect(v, "c"), [200.0, 0, 60, 10]);
		});

		test("nested subgrid and intrinsic track sizing from subgrid item content", () -> {
			var v = view('<div style="display:grid;grid-template-columns:max-content 100px;column-gap:10px;width:300px">'
				+ '<div style="display:grid;grid-column:1 / span 2;grid-template-columns:subgrid">'
				+ '<div style="display:grid;grid-column:1 / span 2;grid-template-columns:subgrid">'
				+ '<div id=a style="width:70px;height:10px"></div><div id=b style="height:10px"></div>'
				+ '</div></div></div>');
			equals(rect(v, "a"), [0.0, 0, 70, 10]);
			equals(rect(v, "b"), [80.0, 0, 100, 10]);
		});
	});

	describe("CSS Polish — Anchor Positioning", () -> {
		test("position-anchor with anchor() insets and anchor-size()", () -> {
			var v = view('<div style="position:relative;width:400px;height:300px">'
				+ '<div id=anc style="anchor-name:--btn;margin-left:50px;margin-top:40px;width:120px;height:30px"></div>'
				+ '<div id=tip style="position:absolute;position-anchor:--btn;top:anchor(bottom);left:anchor(left);width:anchor-size(width);height:20px"></div>'
				+ '</div>');
			equals(rect(v, "anc"), [50.0, 40, 120, 30]);
			equals(rect(v, "tip"), [50.0, 70, 120, 20]);
		});

		test("explicit anchor name, center/percentage sides, and fallback", () -> {
			var v = view('<div style="position:relative;display:flow-root;width:400px;height:300px">'
				+ '<div id=anc style="anchor-name:--target;margin-left:100px;margin-top:60px;width:80px;height:40px"></div>'
				+ '<div id=a style="position:absolute;top:anchor(--target center);left:anchor(--target 50%);width:20px;height:anchor-size(--target height)"></div>'
				+ '<div id=fb style="position:absolute;top:anchor(--missing bottom, 15px);left:anchor(--missing right, 25px);width:10px;height:10px"></div>'
				+ '</div>');
			equals(rect(v, "a"), [140.0, 80, 20, 40]);
			equals(rect(v, "fb"), [25.0, 15, 10, 10]);
		});
	});

	describe("CSS Polish — -webkit-line-clamp", () -> {
		test("a vertical -webkit-box's lines are cut, no other box's", () -> {
			var text = "width:20px;line-height:10px;-webkit-line-clamp:2", words = "aaaa bbbb cccc dddd";
			var v = view('<div id=a style="$text;display:-webkit-box;-webkit-box-orient:vertical">$words</div>'
				+ '<div id=b style="$text;display:-webkit-box;-webkit-box-orient:vertical;position:absolute">$words</div>'
				+ '<div id=c style="$text;-webkit-box-orient:vertical">$words</div>'
				+ '<div style="display:-webkit-box;-webkit-box-orient:vertical"><p style="margin:0;height:10px"></p><p id=d style="margin:0;height:10px"></p></div>');
			equals([for (id in ["a", "b", "c"]) rect(v, id)[3]], [20.0, 20, 40]);
			equals(rect(v, "d")[1], 70.0);
		});

		test("through the blocks inside, until the clamp goes", () -> {
			var p = '<p style="margin:0">aaaa bbbb</p>';
			var v = view('<div id=a style="width:20px;line-height:10px;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:3">$p<div>$p$p</div></div>'
				+ '<div id=b style="width:20px;line-height:10px;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2">$p$p</div>');
			equals([rect(v, "a")[3], rect(v, "b")[3]], [30.0, 20]);
			v.watch();
			v.document.getElementById("a").setAttribute("style", "width:20px;line-height:10px");
			v.update();
			equals(rect(v, "a")[3], 60.0);
		});
	});

	test("a line breaks beside an inline-block as its parent wraps", () -> {
		var v = view('<div style="width:30px;white-space:nowrap">' + [for (id in ["a", "b"]) '<div id=$id style="display:inline-block;white-space:normal;width:20px;height:10px"></div>'].join("") + '</div>');
		equals([rect(v, "b")[0], rect(v, "b")[1]], [20.0, rect(v, "a")[1]]);
	});

	describe("CSS Polish — Multi-Column Layout", () -> {
		test("inline-blocks over several columns", () -> {
			var items = [for (i in 0...40) '<i id=i$i style="display:inline-block;width:80px;height:20px"></i>'].join(" ");
			var v = view('<div id=mc style="width:320px;column-count:3;column-gap:10px">$items</div>');
			var last = v.fragments.absolute(v.boxesOf(v.document.getElementById("i39"))[0].cacheFragment);
			assert(last.x > 200 && last.y < 14 * 24);
		});
		test("column-count and column-gap distribute blocks into balanced columns", () -> {
			var v = view('<div id=mc style="width:320px;column-count:3;column-gap:10px">'
				+ '<div id=b1 style="height:40px"></div>'
				+ '<div id=b2 style="height:40px"></div>'
				+ '<div id=b3 style="height:40px"></div>'
				+ '</div>');
			// (320 - 2*10) / 3 = 100px per column
			equals(rect(v, "b1"), [0.0, 0, 100, 40]);
			equals(rect(v, "b2"), [110.0, 0, 100, 40]);
			equals(rect(v, "b3"), [220.0, 0, 100, 40]);
			equals(rect(v, "mc")[3], 40.0);
		});

		test("column-width computes column count per CSS Multicol §3.4", () -> {
			var v = view('<div id=mc style="width:230px;column-width:100px;column-gap:10px">'
				+ '<div id=b1 style="height:30px"></div>'
				+ '<div id=b2 style="height:30px"></div>'
				+ '</div>');
			// floor((230 + 10) / (100 + 10)) = 2 columns -> width = (230 - 10) / 2 = 110px
			equals(rect(v, "b1"), [0.0, 0, 110, 30]);
			equals(rect(v, "b2"), [120.0, 0, 110, 30]);
		});

		test("column-span: all spans full width between column rows", () -> {
			var v = view('<div id=mc style="width:210px;columns:2;column-gap:10px">'
				+ '<div id=a1 style="height:20px"></div>'
				+ '<div id=a2 style="height:20px"></div>'
				+ '<div id=sp style="column-span:all;height:30px"></div>'
				+ '<div id=b1 style="height:25px"></div>'
				+ '<div id=b2 style="height:25px"></div>'
				+ '</div>');
			equals(rect(v, "a1"), [0.0, 0, 100, 20]);
			equals(rect(v, "a2"), [110.0, 0, 100, 20]);
			equals(rect(v, "sp"), [0.0, 20, 210, 30]);
			equals(rect(v, "b1"), [0.0, 50, 100, 25]);
			equals(rect(v, "b2"), [110.0, 50, 100, 25]);
		});

		test("break-inside: avoid keeps block intact in next column", () -> {
			var v = view('<div style="width:210px;column-count:2;column-gap:10px;height:50px">'
				+ '<div id=b1 style="height:30px"></div>'
				+ '<div id=b2 style="break-inside:avoid;height:30px"></div>'
				+ '</div>');
			equals(rect(v, "b1"), [0.0, 0, 100, 30]);
			equals(rect(v, "b2"), [110.0, 0, 100, 30]);
		});

		test("column-rule paints divider in column gap", () -> {
			var v = view('<div style="width:220px;column-count:2;column-gap:20px;column-rule:4px solid rgb(255,0,0)">'
				+ '<div style="height:40px"></div>'
				+ '<div style="height:40px"></div>'
				+ '</div>', 240, 60);
			var bmp = paintCpu(v, 240, 60);
			// Gap is x=100..120, center at x=110 -> red rule pixels at (110, 20)
			var p = pixel(bmp, 110, 20);
			assert(p.r > 240 && p.g < 10 && p.b < 10);
			// Outside gap (inside column 1 at x=50) should be white/transparent
			var p2 = pixel(bmp, 50, 20);
			assert(p2.r == 255 && p2.g == 255 && p2.b == 255);
		});
	});

	describe("CSS Polish — backdrop-filter", () -> {
		test("backdrop-filter: blur() blurs sharp boundary behind overlay", () -> {
			var v = view('<div style="position:relative;width:100px;height:100px">'
				+ '<div style="position:absolute;left:0;top:0;width:50px;height:100px;background:rgb(255,0,0)"></div>'
				+ '<div style="position:absolute;left:50px;top:0;width:50px;height:100px;background:rgb(0,0,255)"></div>'
				+ '<div style="position:absolute;left:20px;top:20px;width:60px;height:60px;backdrop-filter:blur(6px)"></div>'
				+ '</div>', 100, 100);
			var bmp = paintCpu(v, 100, 100);
			// Right at the boundary (x=50, y=50) inside the blurred overlay, red and blue must blend!
			var mid = pixel(bmp, 50, 50);
			assert(mid.r > 60 && mid.r < 200);
			assert(mid.b > 60 && mid.b < 200);
			// Outside the overlay (x=48, y=5) must remain sharp pure red
			var sharp = pixel(bmp, 48, 5);
			assert(sharp.r > 245 && sharp.b < 10);
		});

		test("backdrop-filter: grayscale(1) desaturates backdrop", () -> {
			var v = view('<div style="position:relative;width:80px;height:80px;background:rgb(255,0,0)">'
				+ '<div style="position:absolute;left:20px;top:20px;width:40px;height:40px;backdrop-filter:grayscale(1)"></div>'
				+ '</div>', 80, 80);
			var bmp = paintCpu(v, 80, 80);
			var inside = pixel(bmp, 40, 40);
			// Grayscale of pure red (255,0,0): R == G == B ~= 54
			assert(Math.abs(inside.r - inside.g) <= 2 && Math.abs(inside.g - inside.b) <= 2);
			assert(inside.r > 40 && inside.r < 80);
			// Outside remains pure red
			var out = pixel(bmp, 5, 5);
			assert(out.r > 245 && out.g < 10 && out.b < 10);
		});
	});

	describe("CSS Polish — mix-blend-mode & isolation", () -> {
		test("mix-blend-mode: multiply and difference on CPU Canvas", () -> {
			var v = view('<div style="position:relative;width:100px;height:60px">'
				+ '<div style="position:absolute;left:0;top:0;width:50px;height:60px;background:rgb(255,128,0)">'
				+ '  <div style="width:50px;height:60px;background:rgb(0,255,255);mix-blend-mode:multiply"></div>'
				+ '</div>'
				+ '<div style="position:absolute;left:50px;top:0;width:50px;height:60px;background:rgb(255,0,0)">'
				+ '  <div style="width:50px;height:60px;background:rgb(255,255,255);mix-blend-mode:difference"></div>'
				+ '</div>'
				+ '</div>', 100, 60);
			var bmp = paintCpu(v, 100, 60);
			// multiply: (255, 128, 0) * (0, 255, 255) = (0, 128, 0)
			var m = pixel(bmp, 25, 30);
			assert(m.r < 5 && m.g > 115 && m.g < 140 && m.b < 5);
			// difference: |(255, 0, 0) - (255, 255, 255)| = (0, 255, 255)
			var d = pixel(bmp, 75, 30);
			assert(d.r < 5 && d.g > 245 && d.b > 245);
		});

		test("isolation: isolate prevents child mix-blend-mode from blending with outer backdrop", () -> {
			var v = view('<div style="position:relative;width:60px;height:60px;background:rgb(255,0,0)">'
				+ '<div style="width:60px;height:60px;isolation:isolate">'
				+ '  <div style="width:60px;height:60px;background:rgb(255,255,255);mix-blend-mode:difference"></div>'
				+ '</div>'
				+ '</div>', 60, 60);
			var bmp = paintCpu(v, 60, 60);
			// Isolated white difference over transparent isolated group stays white (255,255,255), NOT cyan!
			var p = pixel(bmp, 30, 30);
			assert(p.r > 245 && p.g > 245 && p.b > 245);
		});

		test("mix-blend-mode: difference on UiPainter + SoftCanvas", () -> {
			var v = view('<div style="position:relative;width:60px;height:60px;background:rgb(255,0,0)">'
				+ '<div style="width:60px;height:60px;background:rgb(255,255,255);mix-blend-mode:difference"></div>'
				+ '</div>', 60, 60);
			var bmp = paintSoft(v, 60, 60);
			var p = pixel(bmp, 30, 30);
			assert(p.r < 5 && p.g > 245 && p.b > 245);
		});
	});
}

private function view(body:String, w = 800, h = 600):DocumentView {
	var doc = Dom.parse('<!doctype html><style>body { margin: 0; font: 10px/1 Ahem }</style><body>$body');
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	var v = DocumentView.html(doc, {fonts: f});
	v.layout(w, h);
	return v;
}

private function paintCpu(v:DocumentView, w:Int, h:Int):helder.core.Bitmap {
	var c = new Canvas(w, h);
	c.clear(0xFFFFFFFF);
	var order = new PaintOrder(v.fragments, v.root);
	var bp = new BoxPainter(v.fragments, order, _ -> null);
	bp.paint(c);
	return c.snapshot();
}

private function paintSoft(v:DocumentView, w:Int, h:Int):helder.core.Bitmap {
	var sc = new SoftCanvas();
	sc.groups = true;
	sc.begin(w, h, 0xFFFFFFFF);
	var ui = new UiPainter(sc, w, h);
	ui.begin(sc, w, h, 1, 0, 0, w, h);
	var order = new PaintOrder(v.fragments, v.root);
	var bp = new BoxPainter(v.fragments, order, _ -> null);
	bp.paint(ui);
	ui.end();
	return sc.frame;
}

private function pixel(b:helder.core.Bitmap, x:Int, y:Int):{r:Int, g:Int, b:Int, a:Int} {
	var o = (y * b.width + x) * 4;
	return {r: b.pixels.get(o), g: b.pixels.get(o + 1), b: b.pixels.get(o + 2), a: b.pixels.get(o + 3)};
}

private function rect(v:DocumentView, id:String):Array<Float> {
	var el:Element = v.document.getElementById(id);
	var f = v.fragments;
	for (k in 0...f.count) if (f.kind(k) == Fragments.BOX && helder.engine.ui.box.BoxTree.nodeOf(f.box(k)) == el && inTree(f, k, v.root)) {
		var at = f.absolute(k);
		return [at.x, at.y, f.width(k), f.height(k)];
	}
	return [-1, -1, -1, -1];
}

private function inTree(f:Fragments, id:Int, root:Int):Bool {
	while (id >= 0) {
		if (id == root) return true;
		id = f.parent(id);
	}
	return false;
}
