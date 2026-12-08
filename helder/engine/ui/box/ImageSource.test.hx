package helder.engine.ui.box;

import helder.tools.test.Test;

// HTML's image source selection: srcset with widths and sizes (codeurs.be's
// images: a 3840 px src, a srcset of widths, sizes of 100vw below 768px, else
// 600px), densities, a picture's sources by media and type, a data: URL's commas
function tests() {
	describe("ImageSource", () -> {
		function img(html:String):helder.engine.dom.Element {
			var d = helder.engine.dom.Dom.parse('<body>$html');
			return d.getElementsByTagName("img").item(0);
		}
		final widths = [for (w in [640, 750, 828, 1080, 1200, 1920, 2048, 3840]) '/i?w=$w ${w}w'].join(", ");
		test("widths and sizes: the least at the ratio or above (codeurs.be's)", () -> {
			var el = img('<img src="/i?w=3840" srcset="$widths" sizes="(max-width: 768px) 100vw, 600px">');
			equals([
				ImageSource.pick(el, 1100, 800, 2),
				ImageSource.pick(el, 1100, 800, 1),
				ImageSource.pick(el, 400, 800, 2),
				ImageSource.pick(el, 400, 800, 3),
				ImageSource.pick(el, 1100, 800, 8)
			], ["/i?w=1200", "/i?w=640", "/i?w=828", "/i?w=1200", "/i?w=3840"]);
		});
		test("densities, the src a 1x one", () -> {
			var el = img('<img src="a.png" srcset="b.png 2x, c.png 3x">');
			equals([ImageSource.pick(el, 800, 600, 1), ImageSource.pick(el, 800, 600, 2), ImageSource.pick(el, 800, 600, 2.5), ImageSource.pick(el, 800, 600, 4)],
				["a.png", "b.png", "c.png", "c.png"]);
		});
		test("a picture: its first source whose media matches and whose type is decoded, else the img's", () -> {
			var el = img('<picture><source srcset="a.avif" type="image/avif"><source srcset="wide.webp" media="(min-width: 900px)" type="image/webp">'
				+ '<source srcset="narrow.jpg 1x, narrow2.jpg 2x"><img src="fallback.jpg"></picture>');
			equals([ImageSource.pick(el, 1000, 600, 1), ImageSource.pick(el, 800, 600, 1), ImageSource.pick(el, 800, 600, 2)],
				["wide.webp", "narrow.jpg", "narrow2.jpg"]);
		});
		test("a srcset's URLs as HTML parses them: a data: URL's commas, a candidate without descriptors", () -> {
			equals(Std.string([for (c in ImageSource.srcset("data:image/png;base64,AAA= 2x, b.png, c.png 300w")) c.url + " " + c.w + " " + c.x]),
				"[data:image/png;base64,AAA= 0 2,b.png 0 0,c.png 300 0]");
		});
		test("sizes: its first condition that matches, calc() and viewport units, 100vw where none is given", () -> {
			var el = img('<img srcset="s.png 400w, m.png 800w, l.png 1600w" sizes="(min-width: 1000px) and (orientation: landscape) calc(50vw - 100px), 90vw">');
			var none = img('<img srcset="s.png 400w, m.png 800w, l.png 1600w">');
			// (1200 wide: 500 px, at 1x m; 600 wide: 540 px, m; 1600 wide, no sizes: 1600 px, l)
			equals([ImageSource.pick(el, 1200, 800, 1), ImageSource.pick(el, 600, 800, 1), ImageSource.pick(none, 1600, 800, 1), ImageSource.pick(el, 300, 800, 1)],
				["m.png", "m.png", "l.png", "s.png"]);
		});
	});
}
