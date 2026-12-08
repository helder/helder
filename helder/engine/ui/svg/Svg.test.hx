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
		test("evenodd compound path with trailing clipPath (FedEx logo): counters stay hollow, inline matches standalone", () -> {
			final fedex = '<svg width="99" height="30" viewBox="0 0 99 30" fill="none" xmlns="http://www.w3.org/2000/svg">'
				+ '<title>FedEx</title><g clip-path="url(#clip0_115_25)"><path fill-rule="evenodd" clip-rule="evenodd" '
				+ 'd="M50.1968 11.8773V0H56.9905V29.025H50.1955V27.1459H50.1205C48.8795 28.9868 46.8491 30.0777 44.6318 30.0777'
				+ 'C39.4923 30.0777 35.7464 25.9309 35.1627 21.1227H21.7105C21.7105 23.265 23.4968 25.0718 25.5682 25.0718'
				+ 'C27.3545 25.0718 28.0323 24.6941 28.9255 23.4164H35.5323C33.8032 27.6641 30.5318 29.9945 25.5682 29.9945'
				+ 'C19.6664 29.9945 15.0409 25.7455 15.0409 19.6923C15.0409 18.6791 15.1636 17.7191 15.3927 16.8232H7.70864V29.0223H0V0'
				+ 'H17.1464V6.46909H7.70864V10.5982H16.3568V14.4014C18.0805 11.3414 21.3845 9.46364 25.5682 9.46364'
				+ 'C30.72 9.46364 34.1945 12.1759 35.5432 16.5995C36.7241 12.585 40.0895 9.54682 44.5568 9.54682'
				+ 'C46.7373 9.54682 48.6164 10.1482 50.1218 11.8773H50.1968Z'
				+ 'M25.5695 13.8614C23.7845 13.8614 22.3541 15.0655 21.9259 16.9091H29.2486C28.8914 15.0286 27.5345 13.8614 25.5695 13.8614Z'
				+ 'M42.0095 19.8327C42.0095 22.2695 43.5668 24.6041 46.0718 24.6041C48.8127 24.6041 49.9977 22.3023 49.9977 19.8327'
				+ 'C49.9977 17.2282 48.8795 14.7232 46.0718 14.7232C43.3636 14.7232 42.0095 17.2282 42.0095 19.8327Z'
				+ 'M81.7498 10.5981L73.1003 10.5982H63.8153V6.46909H73.1003V0H56.9916V1.25H71.8503V5.21909H62.5653V11.8482H71.8503'
				+ 'V15.5732H62.5653V23.7855H71.8503V27.7723H56.9916V29.0223H73.1003L81.4866 29.0222L85.4726 24.5113L89.4953 29.0222'
				+ 'H98.1803L89.9098 19.7727L98.0685 10.5981H89.7203L85.8107 15.0736L81.7498 10.5981Z'
				+ 'M73.1003 29.0223V22.5355H63.8153V16.8232H73.1003L73.1003 10.5982L81.2985 19.8109L73.1003 29.0223Z'
				+ 'M80.9231 27.7722H75.8862L82.9718 19.8109L75.8859 11.8481H81.1962L85.8285 16.9533L90.2881 11.8481H95.2841'
				+ 'L88.235 19.775L95.3858 27.7722H90.0554L85.4683 22.6284L80.9231 27.7722Z" fill="black"/></g>'
				+ '<defs><clipPath id="clip0_115_25"><rect width="98.1818" height="30" fill="white"/></clipPath></defs></svg>';
			final standalone = Svg.read(fedex).render(198, 60);
			final doc = helder.engine.dom.Dom.parse('<!doctype html><html><body>$fedex</body></html>');
			final inlineSvg = Svg.of(doc.body.firstElementChild, helder.engine.css.CssCascade.styles(doc)).render(198, 60);
			equals(inlineSvg.pixels.toHex(), standalone.pixels.toHex());
			inline function alphaAt(x:Int, y:Int):Int
				return standalone.pixels.get((y * 198 + x) * 4 + 3);
			// Solid F stem (x=3,y=15 -> 6,30), hollow d counter (46,20 -> 92,40), hollow E interior (60,15 -> 120,30), hollow x interior (85,20 -> 170,40)
			equals([alphaAt(6, 30) > 200, alphaAt(92, 40) == 0, alphaAt(120, 30) == 0, alphaAt(170, 40) == 0], [true, true, true, true]);
		});

		test("an inline one is made when it is drawn, as its document is then", () -> {
			final doc = helder.engine.dom.Dom.parse('<!doctype html><svg viewBox="0 0 4 4"><path d="M0 0H4V4H0Z"/></svg>'), el = doc.body.firstElementChild;
			final svg = Svg.of(el, helder.engine.css.CssCascade.styles(doc));
			el.firstElementChild.setAttribute("d", "M0 0H2V4H0Z");
			final b = svg.render(4, 4).pixels;
			equals([b.get(3), b.get(15)], [255, 0]);
		});

		test("an inline one's text is drawn, in its tspans' paint; a circle's r from CSS", () -> {
			helder.engine.ui.HtmlOpen.use();
			final doc = helder.engine.dom.Dom.parse("<!doctype html><svg width=100 height=40><text y=30 font-size=30><tspan fill=red>M</tspan></text><circle cx=80 cy=20 fill=blue style='r: 10px' /></svg>");
			final image = Svg.of(doc.body.firstElementChild, helder.engine.css.CssCascade.styles(doc)).render(100, 40);
			var red = 0;
			for (i in 0...50 * 40) if (image.pixels.get((Std.int(i / 50) * 100 + i % 50) * 4) > 200) red++;
			equals([red > 60, image.pixels.get((20 * 100 + 80) * 4 + 2) == 255], [true, true]);
		});
	});
}
