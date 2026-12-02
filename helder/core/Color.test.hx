package helder.core;

import helder.tools.test.Test;

// A colour's text read by helder.core.css's CssColors, the one colour parser:
// CSS's grammar whole, a hex's # left out as before
function tests() {
	describe("Color", () -> {
		test("a literal parsed when compiled", () -> {
			var c:Color = '#3366ff';
			equals((c : Int), 0xFF3366FF);
			var t:Color = 'transparent';
			equals((t : Int), 0);
		});
		test("another string when run", () -> {
			var s = 'rgb(255 0 0 / 50%)';
			var c:Color = s;
			equals([c.r, c.g, c.b, c.a], [255, 0, 0, 128]);
		});
		test("as floats", () -> {
			var v = Color.rgb(0xFF0000).toVec4();
			equals([v.x, v.y, v.z, v.w], [1.0, 0.0, 0.0, 1.0]);
		});
		test("a colour's text: hex, names, the functions, color-mix(), a hex without its #", () -> {
			equals([for (s in ["#3366ff80", "rebeccapurple", "hsl(0.5turn 50% 50%)", "lab(50 20 -30)", "color-mix(in srgb, red, blue)", "3366ff", " #abc "])
				(Color.tryParse(s) : Int)], [0x803366FF, 0xFF663399, 0xFF40BFBF, 0xFF856CAA, 0xFF800080, 0xFF3366FF, 0xFFAABBCC]);
		});
		test("not one: null, parse throws; a literal folded when compiled", () -> {
			equals([Color.tryParse("nonsense"), Color.tryParse("currentcolor"), Color.tryParse("#12")], [null, null, null]);
			equals(try {Color.parse("nonsense"); false;} catch (_:Dynamic) true, true);
			// (a channel past an Int's range clamped, not wrapped: WPT's 2d.fillStyle.parse.rgb-clamp-3)
			equals((Color.parse("rgb(-2147483649, 4294967298, -18446744073709551619)") : Int), 0xFF00FF00);
			final c:Color = "oklch(0.7 0.1 200)";
			equals((c : Int), 0xFF40B1B7);
		});
	});
}
