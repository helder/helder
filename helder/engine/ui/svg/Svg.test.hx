package helder.engine.ui.svg;

import helder.tools.test.Test;

function tests() {
	describe("Svg", () -> {
		test("an image's text: its size, a viewBox's ratio", () -> {
			final svg = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" width="20" viewBox="0 0 40 10"><rect width="40" height="10"/></svg>');
			equals([svg.width, svg.height, svg.naturalWidth, svg.ratio], [20.0, 5.0, 20.0, 4.0]);
		});
		test("an image's own sheet: a rule over a presentation attribute", () -> {
			final svg = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><style>.a { fill: #00ff00 }</style>'
				+ '<rect class="a" width="8" height="8" fill="red"/></svg>');
			equals(Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#00ff00"/></svg>').render(8, 8)
				.pixels.toHex(), svg.render(8, 8).pixels.toHex());
		});
		test("a style attribute, then presentation attributes, inherited by a group's shapes", () -> {
			final a = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><g fill="red" style="fill: blue"><rect width="8" height="8"/></g></svg>');
			final b = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="blue"/></svg>');
			equals(a.render(8, 8).pixels.toHex(), b.render(8, 8).pixels.toHex());
		});
		test("currentColor: the painter's, else color's where it is set", () -> {
			final plain = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="currentColor"/></svg>');
			final set = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><g color="#0000ff"><rect width="8" height="8" fill="currentColor"/></g></svg>');
			final blue = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#0000ff"/></svg>');
			final black = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#000"/></svg>');
			equals([plain.render(8, 8).pixels.toHex(), set.render(8, 8, 0xFF00AA00).pixels.toHex()],
				[black.render(8, 8).pixels.toHex(), blue.render(8, 8).pixels.toHex()]);
		});
		test("a use's content inherits from the use; gradients, clips, dashes and transforms drawn", () -> {
			final used = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 8 8">'
				+ '<defs><g fill="red"><rect id="r" width="8" height="8"/></g></defs><use xlink:href="#r" fill="#00ff00"/></svg>');
			final green = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#00ff00"/></svg>');
			equals(used.render(8, 8).pixels.toHex(), green.render(8, 8).pixels.toHex());
			final all = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40">'
				+ '<defs><linearGradient id="g" x1="0" x2="1"><stop offset="0" stop-color="#f00"/><stop offset="1" stop-color="#00f" stop-opacity="0.5"/></linearGradient>'
				+ '<clipPath id="c"><circle cx="20" cy="20" r="18"/></clipPath></defs>'
				+ '<g clip-path="url(#c)" transform="rotate(10 20 20)" opacity="0.8"><rect width="40" height="40" fill="url(#g)"/></g>'
				+ '<path d="M4 36 L36 4" stroke="currentColor" stroke-width="3" stroke-dasharray="4 2" stroke-linecap="round" fill="none"/></svg>');
			final px = all.render(40, 40).pixels;
			// (the clip's corner empty; the gradient's red at the left, inside the circle)
			equals([px.getInt32(0) >>> 24 == 0, px.getInt32((20 * 40 + 4) * 4) >>> 24 > 0], [true, true]);
		});
		test("images without a sheet share one cascade: each its own paint, past the cascade made again", () -> {
			// (the first shape's fill colour)
			function fill(svg:Svg):Int {
				var g:Any = @:privateAccess svg.root;
				while (Std.isOfType(g, helder.engine.ui.svg.Svg.SvgGroup)) g = (cast g : helder.engine.ui.svg.Svg.SvgGroup).children[0];
				return switch (cast g : helder.engine.ui.svg.Svg.SvgShape).style.fill {
					case Rgba(c): c;
					case _: -1;
				}
			}
			final colours = [for (k in 0...300) 0xFF000000 | (k * 40503 & 0xFFFFFF)];
			final svgs = [for (c in colours) Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><g fill="#${StringTools.hex(c & 0xFFFFFF, 6)}">'
				+ '<rect width="8" height="8"/></g></svg>')];
			// (one with a sheet of its own between them: its rules reach no other)
			Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><style>rect { fill: red }</style><rect width="8" height="8"/></svg>');
			final after = Svg.read('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#0000ff"/></svg>');
			equals([for (k in 0...300) if (fill(svgs[k]) != colours[k]) k].concat([fill(after)]), [0xFF0000FF]);
		});
		test("not well-formed, or no svg element: an error", () -> {
			equals([
				(try {Svg.read('<svg xmlns="http://www.w3.org/2000/svg"><rect></svg>'); false;} catch (_:Dynamic) true),
				(try {Svg.read('<html/>'); false;} catch (_:Dynamic) true)
			], [true, true]);
		});
	});
}
