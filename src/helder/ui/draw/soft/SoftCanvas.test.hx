package helder.ui.draw.soft;

import helder.test.Test;
import helder.gfx.Color;

// The CPU's canvas: a rectangle's pixels, its edge's coverage, a rounded
// clip, an opacity group drawn as one, nothing outside what is drawn
function tests() {
	describe("SoftCanvas", () -> {
		#if (target.name == "hxmc")
		function pixel(c:SoftCanvas, x:Int, y:Int):Int
			return c.frame.pixels.getInt32((y * c.frame.width + x) * 4);

		test("text past any bitmap's size: drawn at the largest, stretched", () -> {
			// (25000 px: the glyph's RGBA copy, w * h * 4, past an Int: "Invalid NativeArray length")
			var box = [[{x: 0.0, y: 0.0, on: true}, {x: 0.0, y: 1000.0, on: true}, {x: 1000.0, y: 1000.0, on: true}, {x: 1000.0, y: 0.0, on: true}]];
			var fonts = new helder.text.SystemFonts();
			fonts.add(helder.text.FontEncoder.encode({
				family: "Huge",
				postScriptName: "Huge",
				unitsPerEm: 1000,
				ascender: 800,
				descender: -200,
				glyphs: [{codes: [], advance: 1000, contours: []}, {codes: [97], advance: 1000, contours: box}]
			}));
			var p = new helder.ui.EngineText(fonts).layout("a", new helder.ui.Font("Huge", 25000, 400, false, 1.2), Math.NaN);
			var c = new SoftCanvas();
			c.begin(64, 64, Color.WHITE);
			c.text(p, 0, 0, 25000, Left, Color.BLACK);
			equals(pixel(c, 32, 32), 0xFF000000);
		});

		test("a rectangle: its fill, its half-covered edge", () -> {
			var c = new SoftCanvas();
			c.snap = false;
			c.begin(16, 16, Color.WHITE);
			c.rect(2, 2, 8.5, 8, 0, Color.BLACK, 0, 0);
			equals(pixel(c, 5, 5), 0xFF000000);
			equals(pixel(c, 12, 5), 0xFFFFFFFF);
			// (column 10: half of it, grey)
			var v = pixel(c, 10, 5) & 0xFF;
			assert(v > 120 && v < 136, 'edge $v');
		});

		test("a rounded clip cuts the corner", () -> {
			var c = new SoftCanvas();
			c.begin(16, 16, Color.WHITE);
			c.pushClip(0, 0, 16, 16, 8);
			c.rect(0, 0, 16, 16, 0, Color.BLACK, 0, 0);
			c.popClip();
			equals(pixel(c, 0, 0), 0xFFFFFFFF);
			equals(pixel(c, 8, 8), 0xFF000000);
		});

		test("an opacity group: what overlaps in it not seen through", () -> {
			var c = new SoftCanvas();
			c.groups = true;
			c.begin(16, 16, Color.WHITE);
			c.pushGroup(0.5, 0, 0, 16, 16);
			c.rect(0, 0, 8, 8, 0, Color.BLACK, 0, 0);
			c.rect(0, 0, 8, 8, 0, Color.BLACK, 0, 0);
			c.popOpacity();
			// (black at half over white, once: 128, where each at half would give 64)
			var v = pixel(c, 4, 4) & 0xFF;
			assert(v >= 127 && v <= 128, 'grey $v');
			equals(pixel(c, 12, 12), 0xFFFFFFFF);
		});

		test("bands: a shape across them, painted in order", () -> {
			var c = new SoftCanvas();
			c.snap = false;
			c.begin(64, 100, Color.WHITE);
			c.rect(4, 10, 40, 80, 8, Color.BLACK, 0, 0);
			c.rect(20, 14, 30, 30, 0, Color.rgb(0xFF0000), 0, 0);
			equals(pixel(c, 24, 18), 0xFF0000FF);
			equals(pixel(c, 10, 60), 0xFF000000);
			equals(pixel(c, 60, 60), 0xFFFFFFFF);
			// (a rounded corner: outside it white)
			equals(pixel(c, 4, 10), 0xFFFFFFFF);
		});

		test("a kept frame: only what was damaged drawn, and told", () -> {
			var c = new SoftCanvas();
			c.keep = true;
			var d = new helder.ui.draw.Damage();
			// (the first frame: all of it, whatever was damaged)
			c.begin(16, 16, Color.WHITE);
			d.add(0, 0, 4, 4);
			c.damage(d);
			c.redraw(0);
			c.rect(0, 0, 16, 16, 0, Color.BLACK, 0, 0);
			c.redraw(-1);
			equals(pixel(c, 12, 12), 0xFF000000);
			equals(c.regions, null);
			// (then the rectangle alone)
			c.begin(16, 16, Color.WHITE);
			d.clear();
			d.add(0, 0, 4, 4);
			c.damage(d);
			c.redraw(0);
			c.rect(0, 0, 16, 16, 0, Color.rgb(0xFF0000), 0, 0);
			c.redraw(-1);
			equals(pixel(c, 2, 2), 0xFF0000FF);
			equals(pixel(c, 12, 12), 0xFF000000);
			equals(c.regions.join(","), "0,0,4,4");
		});

		test("a kept frame: a node restyled damages its box, not its rounded and shadowed neighbours'", () -> {
			var ui = new helder.ui.Ui(null, 100, 100), c = new SoftCanvas();
			c.keep = true;
			var look = helder.ui.Style.of({height: 20, margin: [0, 0, 10, 0], borderRadius: 4, background: 0xFF000001, shadows: [{x: 0, y: 1, blur: 2, color: 0x40000000}]});
			var rows = [for (_ in 0...3) new helder.ui.Node()];
			for (r in rows) {
				r.style = look;
				ui.root.append(r);
			}
			function frame() {
				ui.update();
				c.begin(100, 100, Color.WHITE);
				ui.paint(c);
			}
			frame();
			frame();
			rows[1].style = look.with({background: 0xFF000002});
			frame();
			var d = ui.damage;
			equals(d.all, false);
			equals(d.count, 1);
			assert(d.y0(0) >= 20 && d.y1(0) <= 70, 'damaged ${d.y0(0)} to ${d.y1(0)}');
		});

		test("a node's border on one side: drawn there alone", () -> {
			var ui = new helder.ui.Ui(null, 100, 40), c = new SoftCanvas();
			var n = new helder.ui.Node();
			n.style = helder.ui.Style.of({height: 20, borderWidth: [0, 0, 1, 0], borderColor: 0xFFFF0000});
			ui.root.append(n);
			ui.update();
			c.begin(100, 40, Color.WHITE);
			ui.paint(c);
			equals(StringTools.hex(pixel(c, 50, 19), 8), "FF0000FF");
			equals(StringTools.hex(pixel(c, 50, 0), 8), "FFFFFFFF");
			// (markup's: its widths and colour as written)
			n.style = helder.ui.Style.of({height: 20});
			n.styleAttr("borderWidth", "0 0 1 0");
			n.styleAttr("borderColor", "#ff0000");
			ui.update();
			c.begin(100, 40, Color.WHITE);
			ui.paint(c);
			equals(StringTools.hex(pixel(c, 50, 19), 8), "FF0000FF");
		});

		test("a border under a device pixel: one wide, not lost (half scale)", () -> {
			var ui = new helder.ui.Ui(null, 100, 60), c = new SoftCanvas();
			ui.scale = c.scale = 0.5;
			var n = new helder.ui.Node();
			// (its bottom at 44, a device pixel's edge: its 1 px border half a device pixel above it)
			n.style = helder.ui.Style.of({height: 43, borderWidth: [0, 0, 1, 0], borderColor: 0xFFFF0000});
			ui.root.append(n);
			ui.update();
			c.begin(50, 30, Color.WHITE);
			ui.paint(c);
			equals(StringTools.hex(pixel(c, 25, 21), 8), "FF0000FF");
		});

		test("a group past a megabyte, frame after frame", () -> {
			var c = new SoftCanvas();
			c.groups = true;
			for (_ in 0...3) {
				c.begin(700, 500, Color.WHITE);
				c.pushGroup(0.5, 0, 0, 700, 500);
				c.rect(0, 0, 700, 500, 0, Color.BLACK, 0, 0);
				c.rect(0, 0, 700, 500, 0, Color.BLACK, 0, 0);
				c.popOpacity();
				var v = pixel(c, 350, 499) & 0xFF;
				assert(v >= 127 && v <= 128, 'grey $v');
			}
		});
		#end
	});
}
