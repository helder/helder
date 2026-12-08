package helder.engine.ui.box;

import helder.engine.canvas.Canvas;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.ui.HtmlOpen;
import helder.engine.ui.Page;
import helder.engine.ui.draw.DisplayList;
import helder.engine.ui.draw.soft.SoftCanvas;
import helder.tools.test.Test;

// clip-path and masks painted on a CPU canvas and on a window's painter
// (a soft canvas's frame), and what a point hits through them. Boxes of
// 40px, blue (b), on white (.): a string a point asked.
function tests() {
	describe("ClipMask", () -> {
		test("basic shapes", () -> {
			both("clip-path: inset(10px)", [[5, 20], [15, 20], [35, 20]], ".b.");
			both("clip-path: inset(0 round 20px)", [[2, 2], [20, 2], [20, 20]], ".bb");
			both("clip-path: inset(0 round 20px / 8px)", [[2, 1], [20, 1], [1, 20]], ".bb");
			both("clip-path: circle(10px at 10px 10px)", [[10, 10], [18, 18], [25, 10]], "b..");
			both("clip-path: circle()", [[20, 20], [3, 3], [20, 2]], "b.b");
			both("clip-path: ellipse(50% 25%)", [[20, 20], [3, 20], [20, 5]], "bb.");
			both("clip-path: polygon(0 0, 100% 0, 0 100%)", [[5, 5], [35, 35], [30, 5]], "b.b");
			both("clip-path: polygon(evenodd, 0 0, 40px 0, 40px 40px, 0 40px, 0 0, 10px 10px, 30px 10px, 30px 30px, 10px 30px, 10px 10px)", [[5, 20], [20, 20]], "b.");
			both("clip-path: xywh(10px 0 10px 100%)", [[5, 5], [15, 35], [25, 5]], ".b.");
			both("clip-path: rect(0 20px auto 10px)", [[5, 5], [15, 35], [25, 5]], ".b.");
			both("clip-path: inset(50%)", [[20, 20], [1, 1]], "..");
		});
		test("border-radius: 50% of a box not square: an ellipse", () -> both("border-radius: 50%; height: 20px", [[4, 2], [20, 1], [1, 10], [20, 10]], ".bbb"));
		test("reference boxes, a transform, opacity around them", () -> {
			both("box-sizing: border-box; border: 10px solid blue; clip-path: padding-box", [[5, 20], [15, 20]], ".b");
			both("box-sizing: border-box; padding: 10px; clip-path: circle(100%) content-box", [[2, 2], [20, 20]], ".b");
			both("clip-path: inset(0 20px 0 0); transform: translate(5px, 0)", [[2, 20], [20, 20], [30, 20]], ".b.");
			both("clip-path: polygon(0 0, 20px 0, 20px 40px, 0 40px); transform: translate(5px, 0)", [[2, 20], [20, 20], [30, 20]], ".b.");
		});
		test("turned, and beside rounded clips: a window's clips keep neither", () -> {
			both("clip-path: inset(0 0 20px 0); transform: rotate(45deg)", [[20, 5], [30, 11], [20, 36], [36, 20], [10, 12]], "bb.b.");
			both("background: none; overflow: hidden; border-radius: 20px", [[2, 2], [10, 20], [30, 20]], ".b.",
				'<i style="display:block;width:40px;height:40px;background:blue;clip-path:inset(0 20px 0 0)"></i>');
		});
		test("what it holds is clipped too, inside its own overflow clip", () -> {
			both("background: none; clip-path: polygon(0 0, 100% 0, 0 100%)", [[5, 5], [35, 35]], "b.", '<i style="display:block;width:50px;height:50px;background:blue"></i>');
			both("background: none; overflow: hidden; border-radius: 20px; clip-path: inset(0 20px 0 0)", [[2, 2], [10, 20], [30, 20]], ".b.",
				'<i style="display:block;width:50px;height:50px;background:blue;position:relative"></i>');
		});
		test("gradient masks, placed, sized and clipped", () -> {
			both("mask-image: linear-gradient(to right, black 50%, transparent 50%)", [[10, 20], [30, 20]], "b.");
			both("mask: linear-gradient(black, black) 10px 10px / 10px 10px no-repeat", [[5, 15], [15, 15], [25, 15]], ".b.");
			both("mask: linear-gradient(black, black) 0 0 / 10px 10px space", [[5, 5]], "b");
			both("mask: radial-gradient(circle at 20px 20px, black 10px, transparent 11px)", [[20, 20], [5, 5]], "b.");
			both("box-sizing: border-box; padding: 10px; mask: linear-gradient(black, black) content-box", [[5, 5], [20, 20]], ".b");
			both("-webkit-mask-image: linear-gradient(transparent, transparent)", [[20, 20]], ".");
			both("mask: linear-gradient(white, white) luminance", [[20, 20]], "b");
			both("mask: linear-gradient(black, black) luminance", [[20, 20]], ".");
			// (half of blue over white)
			var c = cpu("mask-image: linear-gradient(rgb(0 0 0 / 50%), rgb(0 0 0 / 50%))");
			equals(Math.abs(c.bitmap.pixels.get((20 * 50 + 20) * 4) - 128) <= 1, true);
		});
		test("layers composited", () -> {
			var ring = "linear-gradient(black, black) 10px 10px / 20px 20px no-repeat";
			both('mask: $ring exclude, linear-gradient(black, black)', [[5, 5], [20, 20]], "b.");
			both('mask: linear-gradient(black, black) subtract, $ring', [[5, 5], [20, 20]], "b.");
			both('mask: linear-gradient(black, black) intersect, $ring', [[5, 5], [20, 20]], ".b");
			both('mask: $ring, linear-gradient(to right, black 5px, transparent 5px)', [[2, 5], [8, 5], [20, 20]], "b.b");
		});
		test("an SVG's alpha; an image that isn't there hides, what isn't drawn doesn't mask", () -> {
			var svg = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='40' height='40'%3E%3Crect width='20' height='40'/%3E%3C/svg%3E";
			both('mask: url(&quot;$svg&quot;)', [[10, 20], [30, 20]], "b.");
			both("mask: url(missing.png)", [[20, 20]], ".");
			both("mask: url(#m)", [[20, 20]], "b");
			both("mask: conic-gradient(black, transparent)", [[20, 20]], "b");
		});
		test("a rounded border without one of its sides keeps its curve", () -> {
			both("box-sizing: border-box; background: none; border: 4px solid blue; border-right: none; border-radius: 20px 0 0 20px",
				[[2, 2], [2, 20], [20, 2], [20, 20], [38, 20], [38, 2]], ".bb..b");
		});
		test("a colour blurred", () -> {
			both("width: 20px; height: 20px; margin: 10px; filter: blur(2px)", [[20, 20], [12, 20], [7, 20], [10, 10]], "bb..");
			for (at in [(x, y) -> cpu("width: 20px; height: 20px; margin: 10px; filter: blur(2px)").bitmap.pixels.get((y * 50 + x) * 4),
				soft(view("width: 20px; height: 20px; margin: 10px; filter: blur(2px)", ""))]) equals(at(8, 20) > 150 && at(8, 20) < 250, true);
		});
		test("filter: blur() blurs elements with children and borders", () -> {
			var style = "width: 20px; height: 20px; margin: 10px; background: none; filter: blur(2px)";
			var body = '<div style="width: 20px; height: 20px; background: black"></div>';
			for (at in [(x, y) -> cpu(style, body).bitmap.pixels.get((y * 50 + x) * 4),
				soft(view(style, body))]) {
				// Center is dark, 2px outside edge is partially blurred (neither 0 nor 255)
				equals(at(20, 20) < 40, true);
				equals(at(8, 20) > 150 && at(8, 20) < 250, true);
			}
		});
		test("a point outside a clip-path misses, a mask changes nothing", () -> {
			equals(hits("clip-path: circle(10px)", 20, 20), "a");
			equals(hits("clip-path: circle(10px)", 2, 2), "body");
			equals(hits("clip-path: inset(50%)", 20, 20), "body");
			equals(hits("clip-path: inset(0 20px 0 0); transform: translate(5px, 0)", 22, 20), "a");
			equals(hits("mask: linear-gradient(transparent, transparent)", 20, 20), "a");
		});
		test("drawn apart over its box alone, kept while the same", () -> {
			var v = view("mask: linear-gradient(black, black)", "");
			var list = new DisplayList(), p = new UiPainter(list, 1000, 1000);
			function paint():Float {
				list.begin();
				p.begin(list, 1000, 1000, 2, 0, 0, 1000, 1000);
				v.paint(p, [0, 0, 1000, 1000]);
				p.end();
				var image = @:privateAccess p.oldMaskeds.iterator().next().image;
				equals([image.width, image.height], [80, 80]);
				return image.pixels.get(2);
			}
			paint();
			var first = @:privateAccess p.oldMaskeds.iterator().next().image;
			paint();
			equals(@:privateAccess p.oldMaskeds.iterator().next().image == first, true);
			v.document.getElementById("a").setAttribute("style", "background: red; mask: linear-gradient(black, black)");
			v.update();
			equals(paint(), 0);
		});
		test("in a window's layers: a fixed box's, an animation's, a scroller's content still shown", () -> {
			equals(page("position: fixed; top: 0; clip-path: polygon(0 0, 100% 0, 0 100%)", [[5, 5], [35, 35]]), "b.");
			equals(page("animation: f 100s linear; mask: linear-gradient(to right, black 50%, transparent 50%)", [[5, 5], [35, 5]]), "b.");
			equals(page("animation: f 100s linear; clip-path: inset(0 20px 0 0)", [[5, 5], [35, 5]]), "b.");
			equals(page("overflow: auto; clip-path: inset(0 20px 0 0)", [[5, 5], [35, 5]], '<p style="margin:0;height:200px;background:#00f">'), "b.");
			// (a known limit: its content is the window's own layer, drawn unmasked)
			equals(page("overflow: auto; mask: linear-gradient(black, black)", [[5, 5]], '<p style="margin:0;height:200px;background:#00f">'), "b");
		});
		test("drawn once while a window scrolls, not at all at opacity 0", () -> {
			var tall = "mask: linear-gradient(black, black); height: 3000px", list = new DisplayList(), p = new UiPainter(list, 50, 4000);
			function drawn(v:DocumentView, y:Int):Null<helder.core.Bitmap> {
				list.begin();
				p.begin(list, 50, 4000, 1, 0, 0, 50, 4000);
				v.paint(p, [0, y, 50, y + 50]);
				p.end();
				for (m in @:privateAccess p.oldMaskeds) return m.image;
				return null;
			}
			for (wide in ["", "; width: 4000px"]) {
				var v = view(tall + wide, ""), first = drawn(v, 10);
				equals(first != null, true);
				equals(drawn(v, 30) == first, true);
			}
			equals(drawn(view(tall + "; opacity: 0", ""), 10), null);
			equals(drawn(view(tall, ""), 3500), null);
		});
		test("set and taken away live", () -> {
			var v = view("", ""), a = v.document.getElementById("a");
			equals(look(soft(v), [[2, 2]]), "b");
			a.setAttribute("style", "clip-path: circle(10px)");
			v.update();
			equals(look(soft(v), [[2, 2], [20, 20]]), ".b");
			a.setAttribute("style", "clip-path: circle(100px)");
			v.update();
			equals(look(soft(v), [[2, 2]]), "b");
			a.setAttribute("style", "");
			v.update();
			equals(look(soft(v), [[2, 2]]), "b");
		});
		test("inline SVG masks cached per-SVG and invariant to unrelated state or layout shifts", () -> {
			var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><rect width="20" height="20" fill="blue"/></svg>';
			var v = DocumentView.html(Dom.parse('<!doctype html><style>body { margin: 0 } .m { width: 40px; height: 40px; mask: linear-gradient(black, black) }</style>'
				+ '<body><div id=s style="height:10px"></div><div id=a class=m>$svg</div><div id=b class=m>$svg</div></body>'));
			v.layout(100, 120);
			v.watch();
			var list = new DisplayList(), p = new UiPainter(list, 100, 120);
			function paint():Array<Null<helder.core.Bitmap>> {
				list.begin();
				p.begin(list, 100, 120, 1, 0, 0, 100, 120);
				v.paint(p, [0, 0, 100, 120]);
				p.end();
				var ba = v.boxesOf(v.document.getElementById("a"))[0];
				var bb = v.boxesOf(v.document.getElementById("b"))[0];
				var ma = @:privateAccess p.oldMaskeds.get(ba), mb = @:privateAccess p.oldMaskeds.get(bb);
				return [ma == null ? null : ma.image, mb == null ? null : mb.image];
			}
			var first = paint();
			equals(first[0] != null && first[1] != null, true);
			// Second paint reuses both cached masked images
			var second = paint();
			equals(second[0] == first[0], true);
			equals(second[1] == first[1], true);
			// Unrelated opacity change on #s shifts PaintOrder state indices; neither mask should miss
			v.document.getElementById("s").setAttribute("style", "height:10px;opacity:0.5");
			v.update();
			var afterOrder = paint();
			equals(afterOrder[0] == first[0], true);
			equals(afterOrder[1] == first[1], true);
			// Mutating #b's inline SVG style invalidates #b alone, not #a
			var rectB = v.document.getElementById("b").firstElementChild.firstElementChild;
			rectB.setAttribute("style", "fill: red");
			v.update();
			var afterSvgB = paint();
			equals(afterSvgB[0] == first[0], true);
			equals(afterSvgB[1] != first[1], true);
		});
		test("kept as a box tree made again paints the same; its coverage kept as what it covers changes", () -> {
			var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="9" height="9"><rect width="9" height="9"/><use href="#s"/></svg>';
			var sprite = '<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0"><symbol id="s"><path id="d" d="M0 0h5v5z"/></symbol></svg>';
			var v = DocumentView.html(Dom.parse('<!doctype html><style>body { margin: 0 } #a { height: 80px; mask: linear-gradient(black, #000a) } .t rect { fill: red } .u u { color: red }</style>'
				+ '<body id=body><div id=a><p id=p>some <u><b id=b>text</b></u> $svg</p></div><div id=c></div>$sprite</body>'));
			v.layout(100, 120);
			v.watch();
			var list = new DisplayList(), p = new UiPainter(list, 100, 120), el = id -> v.document.getElementById(id);
			function paint():helder.core.Bitmap {
				list.begin();
				p.begin(list, 100, 120, 1, 0, 0, 100, 120);
				v.paint(p, [0, 0, 100, 120]);
				p.end();
				return @:privateAccess p.oldMaskeds.get(v.boxesOf(el("a"))[0]).image;
			}
			// (the tree made again, and one thing more: whether the same image is drawn)
			function kept(change:() -> Void):Bool {
				var was = paint(), box = v.boxesOf(el("a"))[0];
				change();
				v.update();
				@:privateAccess v.redone(DocumentView.TREE);
				assert(v.boxesOf(el("a"))[0] != box, "its box made again");
				return paint() == was;
			}
			equals(kept(() -> {}), true);
			equals(kept(() -> el("c").innerHTML = "<p>more</p>"), true);
			var cover = @:privateAccess p.coverages[0].coverage;
			equals(kept(() -> el("b").textContent = "word"), false);
			equals(kept(() -> el("b").setAttribute("style", "color: blue")), false);
			equals(kept(() -> el("b").parentElement.setAttribute("style", "text-decoration-color: green")), false);
			equals(kept(() -> el("p").setAttribute("style", "padding-left: 3px")), false);
			equals(kept(() -> el("d").setAttribute("d", "M0 0h9v5z")), false);
			equals(kept(() -> el("d").setAttribute("style", "fill: green")), false);
			equals(kept(() -> {}), true);
			equals(kept(() -> {
				el("body").setAttribute("class", "t");
				el("c").setAttribute("style", "display: none");
			}), false);
			equals(@:privateAccess [p.coverages.length == 1, p.coverages[0].coverage == cover], [true, true]);
			equals(kept(() -> el("a").setAttribute("style", "mask: linear-gradient(#000a, black)")), false);
		});
		test("rounded clip-path wholly inside overflow border-radius stays on GPU clip", () -> {
			both("overflow: hidden; border-radius: 6px; clip-path: inset(6px 4px round 6px)", [[2, 2], [20, 2], [2, 20], [20, 20], [38, 20]], "...b.");
			var v = view("overflow: hidden; border-radius: 6px; clip-path: inset(6px 4px round 6px)", "");
			var list = new DisplayList(), p = new UiPainter(list, 50, 50);
			list.begin();
			p.begin(list, 50, 50, 1, 0, 0, 50, 50);
			v.paint(p, [0, 0, 50, 50]);
			p.end();
			var count = 0;
			for (_ in @:privateAccess p.oldMaskeds) count++;
			equals(count, 0);
		});
		test("framed painter retains cached ClipMasks across skipped frames and evicts after TTL", () -> {
			var v = view("mask: linear-gradient(black, black)", "");
			var list = new DisplayList(), p = new UiPainter(list, 50, 50);
			p.frame();
			list.begin();
			p.begin(list, 50, 50, 1, 0, 0, 50, 50);
			v.paint(p, [0, 0, 50, 50]);
			p.end();
			p.frame();
			var first:Null<helder.core.Bitmap> = null;
			for (m in @:privateAccess p.oldMaskeds) first = m.image;
			equals(first != null, true);
			// Skip painting for 2 frames (simulating an unrepainted retained layer): still cached
			p.frame();
			p.frame();
			list.begin();
			p.begin(list, 50, 50, 1, 0, 0, 50, 50);
			v.paint(p, [0, 0, 50, 50]);
			p.end();
			p.frame();
			var reused:Null<helder.core.Bitmap> = null;
			for (m in @:privateAccess p.oldMaskeds) reused = m.image;
			equals(reused == first, true);
			// After MASK_TTL frames without painting, the entry is evicted
			for (_ in 0...10) p.frame();
			var remaining = 0;
			for (_ in @:privateAccess p.oldMaskeds) remaining++;
			equals(remaining, 0);
		});
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		test("GPU destination-in masking matches CPU reference for gradients, luminance, multi-layer, animated subtrees, and scrollers", () -> {
			var device = helder.gfx.Device.create(helder.gfx.Surface.headless(50, 50));
			var r = new helder.engine.ui.draw.Renderer(device);
			r.groups = true;
			var pixels = haxe.io.Bytes.alloc(50 * 50 * 4);
			function renderGpu(v:DocumentView, p:UiPainter):Array<Int> {
				var list = new DisplayList();
				list.target = r;
				var enc = device.beginFrame();
				list.begin();
				p.begin(list, 50, 50, 1, 0, 0, 50, 50);
				v.paint(p, [0, 0, 50, 50]);
				p.end();
				r.begin(50, 50);
				list.replay(r);
				r.prepare(enc);
				enc.beginPass(({colors: [{load: Clear, clear: new helder.core.math.Vec4(1, 1, 1, 1)}]} : helder.gfx.PassDesc));
				r.end(enc);
				enc.endPass();
				device.readPixels(pixels);
				device.endFrame();
				return [for (i in 0...50 * 50) pixels.get(i * 4)];
			}
			// 1. Gradient, luminance, multi-layer, and polygon+mask match CPU reference
			var cases = [
				"mask-image: linear-gradient(to right, black 50%, transparent 50%)",
				"mask: radial-gradient(circle at 20px 20px, black 10px, transparent 11px)",
				"mask: linear-gradient(white, white) luminance",
				"mask: linear-gradient(black, black) 10px 10px / 20px 20px no-repeat exclude, linear-gradient(black, black)",
				"clip-path: polygon(0 0, 40px 0, 0 40px); mask-image: linear-gradient(to right, black 50%, transparent 50%)"
			];
			for (style in cases) {
				var c = cpu(style), v = view(style, ""), p = new UiPainter(null, 50, 50);
				var gpuR = renderGpu(v, p);
				var maxDiff = 0;
				for (y in 0...50) for (x in 0...50) {
					var diff = Std.int(Math.abs(gpuR[y * 50 + x] - c.bitmap.pixels.get((y * 50 + x) * 4)));
					if (diff > maxDiff) maxDiff = diff;
				}
				assert(maxDiff <= 2, 'GPU vs CPU max red diff=$maxDiff for $style');
				// Must NOT fall back to CPU oldMaskeds cache
				var cpuCached = 0;
				for (_ in @:privateAccess p.oldMaskeds) cpuCached++;
				equals(cpuCached, 0);
			}
			// 2. Animated subtree inside masked container reuses cached maskImage with zero CPU subtree rasterization
			var v = view("background: none; mask-image: linear-gradient(to right, black 50%, transparent 50%)",
				'<i id=child style="display:block;width:15px;height:40px;background:blue;margin-left:0px"></i>');
			var p = new UiPainter(null, 50, 50);
			var frame1 = renderGpu(v, p);
			equals(frame1[20 * 50 + 5] < 10, true);
			equals(frame1[20 * 50 + 25] > 245, true);
			var cachedMask = @:privateAccess p.coverages[0].maskImage;
			equals(cachedMask != null, true);
			// Move child into masked-out right half (x=15..30): left part (x=16) visible, right part (x=25) masked out
			v.document.getElementById("child").setAttribute("style", "display:block;width:15px;height:40px;background:blue;margin-left:15px");
			v.update();
			var frame2 = renderGpu(v, p);
			equals(frame2[20 * 50 + 5] > 245, true);
			equals(frame2[20 * 50 + 17] < 10, true);
			equals(frame2[20 * 50 + 25] > 245, true);
			// Same cached maskImage reused across animated frames!
			equals(@:privateAccess p.coverages[0].maskImage == cachedMask, true);
			// 3. Masked scroller in Page (hosted layer inside masked container) is now masked on GPU!
			var pg = new Page(50, 50, null, null, @:privateAccess HtmlOpen.cascade);
			HtmlOpen.use();
			pg.document.body.innerHTML = '<style>body { margin: 0 } #a { width: 40px; height: 40px; overflow: auto; mask-image: linear-gradient(to right, black 50%, transparent 50%) }</style>'
				+ '<div id=a><p style="margin:0;height:200px;background:#00f"></p></div>';
			pg.update();
			var enc = device.beginFrame();
			r.begin(50, 50);
			pg.paint(r);
			r.prepare(enc);
			enc.beginPass(({colors: [{load: Clear, clear: new helder.core.math.Vec4(1, 1, 1, 1)}]} : helder.gfx.PassDesc));
			r.end(enc);
			enc.endPass();
			device.readPixels(pixels);
			device.endFrame();
			equals(pixels.get((20 * 50 + 10) * 4) < 10, true);
			equals(pixels.get((20 * 50 + 30) * 4) > 245, true);
			device.dispose();
		});
		#end
	});
}

private function view(style:String, inside:String):DocumentView {
	var v = DocumentView.html(Dom.parse('<!doctype html><style>body { margin: 0 } #a { width: 40px; height: 40px; background: blue }</style>'
		+ '<body id=body><div id=a style="$style">$inside</div>'));
	v.layout(50, 50);
	v.watch();
	return v;
}

private function cpu(style:String, inside = ""):Canvas {
	var c = new Canvas(50, 50);
	view(style, inside).paint(c);
	return c;
}

private function look(at:(Int, Int) -> Int, points:Array<Array<Int>>):String
	return [for (p in points) at(p[0], p[1]) > 127 ? "." : "b"].join("");

private function both(style:String, points:Array<Array<Int>>, want:String, inside = "") {
	var c = cpu(style, inside);
	equals('$style: ' + look((x, y) -> c.bitmap.pixels.get((y * 50 + x) * 4), points), '$style: $want');
	equals('$style, soft: ' + look(soft(view(style, inside)), points), '$style, soft: $want');
}

private function hits(style:String, x:Float, y:Float):String
	return (cast view(style, "").hit(x, y).node : Element).id;

// (the view on a window's painter, its frame drawn on the CPU: a pixel's red)
private function soft(v:DocumentView):(Int, Int) -> Int {
	var list = new DisplayList(), p = new UiPainter(list, 50, 50), soft = new SoftCanvas();
	p.begin(list, 50, 50, 1, 0, 0, 50, 50);
	v.paint(p, [0, 0, 50, 50]);
	p.end();
	soft.begin(50, 50, helder.core.Color.WHITE);
	list.replay(soft);
	return (x, y) -> soft.frame.pixels.get((y * 50 + x) * 4);
}

private function page(style:String, points:Array<Array<Int>>, inside = ""):String {
	var p = new Page(50, 50, null, null, @:privateAccess HtmlOpen.cascade), list = new DisplayList(), soft = new SoftCanvas();
	HtmlOpen.use();
	p.document.body.innerHTML = '<style>@keyframes f { from { opacity: 1 } to { opacity: 0.9 } } body { margin: 0 } #a { width: 40px; height: 40px; background: blue }</style><div id=a style="$style">$inside</div>';
	p.update();
	p.paint(list);
	soft.begin(50, 50, helder.core.Color.WHITE);
	list.replay(soft);
	return look((x, y) -> soft.frame.pixels.get((y * 50 + x) * 4), points);
}
