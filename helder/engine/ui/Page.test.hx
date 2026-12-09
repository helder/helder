package helder.engine.ui;

import helder.tools.test.Test;

// A window's document as its root (Page): laid out at the window's size, a
// press and release a click on the element under them, Tab the focus, the
// wheel the viewport's scroll, its accessibility tree the document's
function tests() {
	describe("Page", () -> {
		test("a click, the focus, the scroll, the tree", () -> {
			// (style strings made when the program runs: the cascade's)
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			var b = doc.createElement("button");
			b.textContent = "Go";
			b.setAttribute("style", "display:block;width:80px;height:30px");
			var tall = doc.createElement("div");
			tall.setAttribute("style", "height:500px");
			doc.body.append(b, tall);
			var clicks = 0;
			b.addEventListener("click", _ -> clicks++);
			page.update();
			page.pointerDown(20, 20, 1);
			page.pointerUp(20, 20, 1);
			page.keyDown(Key.TAB, 0);
			page.wheel(50, 50, 0, 120);
			page.update();
			var t = page.accessTree();
			var names = [for (id in t.order) if (t.nodes.get(id).role == helder.engine.ui.access.Role.Button) t.nodes.get(id).name];
			equals([Std.string(clicks), Std.string(page.focused == b), Std.string(page.scrollY), names.join(",")], ["1", "true", "120", "Go"]);
		});

		test("the accessibility tree made again only when what it reads changed: not for a hover, nor a scroll under way", () -> {
			var time = 100.0, was = Page.now;
			Page.now = () -> time;
			var page = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.innerHTML = '<a href=x style="display:block;height:30px">one</a><div style="height:500px"></div>';
			page.update();
			page.update();
			var first = page.accessTree();
			page.pointerMove(20, 10);
			page.update();
			var hovered = page.accessTree();
			page.scrollTo(0, 50);
			page.update();
			var scrolling = page.accessTree();
			time += 1;
			page.update();
			var rested = page.accessTree();
			doc.body.append(doc.createElement("button"));
			page.update();
			var changed = page.accessTree();
			Page.now = was;
			equals([hovered == first, scrolling == first, rested == first, changed == rested], [true, true, false, false]);
		});

		test("the device's input and the system's settings: what hover, pointer and the preference queries match, live", () -> {
			var page = new Page(200, 100, null, null, (d, media, _) -> new helder.engine.ui.box.CascadeStyles(helder.engine.css.CssCascade.styles(d, {media: media})));
			var doc = page.document;
			var style = doc.createElement("style");
			style.textContent = "p { color: red } @media (hover: hover) and (pointer: fine) { p { color: blue } } @media (prefers-reduced-motion: reduce) and (inverted-colors) { p { color: green } }";
			var p = doc.createElement("p");
			p.textContent = "x";
			doc.head.append(style);
			doc.body.append(p);
			page.update();
			inline function colour():String
				return StringTools.hex(page.view.styles.style(p).text.colour);
			// (none given: a printed page's, no hover, no pointer, no preference)
			var none = colour();
			var prefs:helder.engine.css.CssMedia.CssMediaPrefs = {
				pointer: "fine",
				anyPointer: "fine",
				hover: "hover",
				anyHover: "hover",
				reducedMotion: false,
				contrast: "no-preference",
				forcedColors: false,
				invertedColors: false
			};
			page.prefs = prefs;
			page.update();
			var mouse = colour();
			page.prefs = {
				pointer: "fine",
				anyPointer: "fine",
				hover: "hover",
				anyHover: "hover",
				reducedMotion: true,
				contrast: "more",
				forcedColors: false,
				invertedColors: true
			};
			page.update();
			equals([none, mouse, colour()], ["FFFF0000", "FF0000FF", "FF008000"]);
		});

		slow("a long document: laid out where it is seen, the rest between the loop's turns; what is at the top kept there", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.innerHTML = [for (k in 0...30000) '<p id=p$k>paragraph $k, words enough to wrap at another width</p>'].join("");
			page.update();
			var partial = page.view.partial, p = doc.getElementById("p8");
			page.scrollTo(0, page.scrollY + doc.host.rects(p)[0][1]);
			page.update();
			var top = doc.host.rects(p)[0][1];
			page.resize(150, 300);
			page.update();
			equals(partial, true);
			equals([top, doc.host.rects(p)[0][1]], [0.0, 0.0]);
			// (a scroll past what is laid out: laid out to there, not stopped at the cut)
			page.scrollTo(0, 20000);
			equals(page.scrollY, 20000.0);
			var tasks = helder.core.async.Idle.tasks, t0 = haxe.Timer.stamp();
			while (page.view.partial && haxe.Timer.stamp() - t0 < 20)
				for (f in tasks.copy()) if (!f()) tasks.remove(f);
			equals(page.view.partial, false);
		});
		test("a document made from code, styled in the open world: body's margins HTML's 8px, as a browser's, a child's top margin through them", () -> {
			// (tests/typescript/helder/frames.ts's box: Chromium's getBoundingClientRect, 8, 10)
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document, box = doc.createElement("div");
			box.setAttribute("style", "width: 120px; height: 40px; margin-top: 10px");
			doc.body.append(box);
			page.update();
			equals(doc.host.rects(box)[0], [8.0, 10.0, 120.0, 40.0]);
		});
		test("styles a restyle swapped let go: a window resized across a media query again and again keeps none of the old ones", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<style>@media (max-width: 350px) { p { font-size: 20px } }</style>' + [for (k in 0...20) '<p>paragraph $k</p>'].join("");
			page.update();
			var inlines = @:privateAccess page.view.fonts.inlines;
			// (the styles the font sets' lookups hold, both generations)
			function held():Int
				return Lambda.count({iterator: @:privateAccess inlines.byStyle.keys}) + Lambda.count({iterator: @:privateAccess inlines.olderStyle.keys});
			function resizes(n:Int)
				for (_ in 0...n) {
					page.resize(300, 300);
					page.update();
					page.resize(400, 300);
					page.update();
				}
			resizes(2);
			var settled = held();
			resizes(5);
			assert(settled > 0);
			equals(held(), settled);
		});
		slow("a text set on an element of a long document (textContent): its boxes made again, not the whole tree, laid out in part or whole", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.innerHTML = [for (k in 0...30000) '<p>paragraph $k</p>'].join("") + '<div id=f style="position: fixed; bottom: 0">a</div>';
			page.update();
			var tree = page.view.tree, f = doc.getElementById("f");
			// (past where its making stopped: made as it is later, nothing made now)
			f.textContent = "b";
			page.update();
			equals([page.view.tree == tree, page.view.tree.partial], [true, true]);
			var tasks = helder.core.async.Idle.tasks, t0 = haxe.Timer.stamp();
			while (page.view.partial && haxe.Timer.stamp() - t0 < 20)
				for (t in tasks.copy()) if (!t()) tasks.remove(t);
			equals(page.view.boxesOf(f.firstChild)[0].text, "b");
			f.textContent = "cc";
			page.update();
			equals(page.view.tree == tree, true);
			equals(page.view.boxesOf(f.firstChild)[0].text, "cc");
		});
		slow("a resize of a long document: its extent the one last measured whole while laid out in part again, then the new one", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = [for (k in 0...8000) '<p>paragraph $k, words enough to wrap at another width</p>'].join("");
			page.update();
			function whole() {
				var tasks = helder.core.async.Idle.tasks, t0 = haxe.Timer.stamp();
				while (page.view.partial && haxe.Timer.stamp() - t0 < 20)
					for (t in tasks.copy()) if (!t()) tasks.remove(t);
			}
			whole();
			var before = @:privateAccess page.docHeight;
			page.scrollTo(0, before / 2);
			page.update();
			page.resize(200, 300);
			page.update();
			// (laid out in part: its scrollbar's thumb placed against the extent it had, not at the bottom of what is laid out)
			var partial = page.view.partial, during = @:privateAccess page.docHeight;
			whole();
			var after = @:privateAccess page.docHeight;
			equals([partial, during == before, after > before], [true, true, true]);
		});
		slow("a long document's paint order: what is seen and around it, not the whole document's, however it is asked for", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = [for (k in 0...30000) '<p>paragraph $k</p>'].join("");
			page.update();
			var tasks = helder.core.async.Idle.tasks, t0 = haxe.Timer.stamp();
			while (page.view.partial && haxe.Timer.stamp() - t0 < 20)
				for (f in tasks.copy()) if (!f()) tasks.remove(f);
			equals(page.view.partial, false);
			// (asked for before any paint gave a window: the whole document's order was 120k steps here)
			assert(page.view.order.count < 2000);
			page.scrollTo(0, 500000);
			page.paint(new helder.engine.ui.draw.DisplayList());
			assert(page.view.order.count < 2000);
		});
		test("controls however their elements were made: an input parsed typed into, a textarea and a select the DOM made", () -> {
			var page = new Page(300, 200, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			doc.body.innerHTML = '<input id=i style="display:block;width:200px;height:20px">';
			page.update();
			// (its control given before its box was made: the tree not made again for it, a page of them laid out once)
			var tree = page.view.tree;
			page.update();
			var kept = page.view.tree == tree;
			var input:helder.engine.dom.HTMLInputElement = cast doc.getElementById("i");
			page.pointerDown(20, 10, 1);
			page.pointerUp(20, 10, 1);
			page.textInput("abc");
			var area = doc.createElement("textarea"), select = doc.createElement("select");
			doc.body.append(area, select);
			page.update();
			equals([input.value, Std.string(helder.engine.ui.controls.TextControl.of(area) != null), Std.string(helder.engine.ui.box.ReplacedContent.of(select) != null), Std.string(kept)],
				["abc", "true", "true", "true"]);
		});
		test("an img's source chosen by its srcset and sizes at the window's pixel ratio, chosen again at another", () -> {
			var loaded = [];
			var page = new Page(1100, 800, null, {
				url: "https://x.test/",
				image: u -> {
					loaded.push(u);
					return new helder.core.Bitmap(4, 4);
				}
			}, @:privateAccess HtmlOpen.cascade);
			page.scale = 2;
			page.document.body.innerHTML = '<img src="/i?w=3840" srcset="/i?w=640 640w, /i?w=1200 1200w, /i?w=3840 3840w" sizes="(max-width: 768px) 100vw, 600px">';
			page.update();
			var first = loaded.copy();
			page.scale = 1;
			page.update();
			equals([first.join(","), loaded[loaded.length - 1]], ["https://x.test/i?w=1200", "https://x.test/i?w=640"]);
		});
		test("a navigation lets the last document go: images it shares kept, the rest, its scroll offsets and fragments released", () -> {
			var loaded = [];
			var page = new Page(400, 300, null, {
				url: "https://x.test/",
				image: u -> {
					loaded.push(u);
					return new helder.core.Bitmap(40, 20);
				}
			}, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<style>body { margin: 0 } img { display: block } #s { height: 50px; overflow: auto }</style><img src="/a"><img src="/b"><div id=s><div style="height: 500px"></div></div>'
				+ [for (k in 0...200) '<p>row $k</p>'].join("");
			page.update();
			var view = @:privateAccess page.view, old = page.document.getElementById("s");
			view.scrolls.set(old, [0.0, 30.0]);
			var a = @:privateAccess view.loaded.get("https://x.test/a"), most = view.fragments.count;
			var doc = page.document, next = helder.engine.dom.Dom.parse('<!doctype html><style>body { margin: 0 } img { display: block }</style><img id=a src="/a"><img src="/c">');
			view.navigated();
			doc.documentElement.replaceWith(doc.adoptNode(next.documentElement));
			@:privateAccess {
				page.laidWidth = Math.NaN;
				page.stale = true;
			}
			page.update();
			var box = @:privateAccess view.boxesOf(doc.getElementById("a"))[0];
			var keys = [for (k in @:privateAccess view.loaded.keys()) k];
			keys.sort(Reflect.compare);
			equals([
				loaded.join(","),
				keys.join(","),
				Std.string(box.image == a),
				Std.string(view.scrolls.exists(old)),
				Std.string(view.fragments.count < most),
				Std.string(@:privateAccess view.spare == null)
			], [
				"https://x.test/a,https://x.test/b,https://x.test/c",
				"https://x.test/a,https://x.test/c",
				"true",
				"false",
				"true",
				"true"
			]);
		});
		test("lazy images loaded as a scroll nears them, laid out at their size then", () -> {
			var loaded = [];
			var page = new Page(400, 300, null, {
				url: "https://x.test/",
				image: u -> {
					loaded.push(u);
					return new helder.core.Bitmap(40, 20);
				}
			}, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<style>body { margin: 0 } img { display: block }</style><img src="/a" loading=lazy><div style="height: 4000px"></div><img id=b src="/b" loading=lazy><img src="/c">';
			page.update();
			var first = loaded.copy();
			page.scrollTo(0, 3000);
			page.update();
			var b = @:privateAccess page.view.boxesOf(page.document.getElementById("b"))[0];
			equals([first.join(","), loaded.join(","), Std.string(@:privateAccess page.view.fragments.height(page.view.fragmentOf(b)))],
				// (the eager one as the tree is made, the lazy one in view after its layout, before the frame)
				["https://x.test/c,https://x.test/a", "https://x.test/c,https://x.test/a,https://x.test/b", "20"]);
		});
		test("an image decoded off the loop's thread: its box at its size at once, its pixels shown once decoded", () -> {
			var rgba = haxe.io.Bytes.alloc(3 * 2 * 4);
			rgba.fill(0, rgba.length, 255);
			var png = helder.web.image.png.PngEncoder.encode(rgba, 3, 2);
			var page = new Page(400, 300, null, {url: "https://x.test/", imageLater: (u, done) -> helder.engine.ui.box.ImageDecodes.start(png, done)}, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<img id=i src="/a.png">';
			page.update();
			var b = @:privateAccess page.view.boxesOf(page.document.getElementById("i"))[0];
			var first = [b.image.width, b.image.height];
			var loop = helder.core.async.Loop.current();
			loop.settle();
			loop.turn(0);
			equals([first, [b.image.width, b.image.height], [helder.engine.ui.box.ImageDecodes.pending(b.image) ? 1 : 0]], [[3, 2], [3, 2], [0]]);
		});
		test("a canvas's width and height are its natural size: its ratio kept where CSS gives one side", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<canvas id=c width=80 height=40 style="max-width: 40px"></canvas>';
			var el = page.document.getElementById("c");
			function size() {
				page.update();
				return page.document.host.rects(el)[0].slice(2);
			}
			var first = size();
			el.setAttribute("height", "80");
			equals([first, size()], [[40.0, 20.0], [40.0, 40.0]]);
		});
		test("a canvas element's 2D context draws its box's pixels, shown the next frame; a width set clears it", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<canvas id=c width=20 height=10></canvas>';
			page.update();
			page.paint(new helder.engine.ui.draw.DisplayList());
			var el:helder.engine.dom.HTMLCanvasElement = cast page.document.getElementById("c");
			var ctx = el.getContext("2d");
			ctx.fillStyle = "#ff0000";
			ctx.fillRect(0, 0, 20, 10);
			var b = @:privateAccess page.view.boxesOf(el)[0];
			var px = b.image.pixels.getInt32(0);
			equals([b.image == el.bitmap(), @:privateAccess page.stale || @:privateAccess page.canvases.length == 1, px != 0, el.drawn], [true, true, true, true]);
			page.paint(new helder.engine.ui.draw.DisplayList());
			// (shown: told again at the next drawing)
			equals(el.drawn, false);
			el.width = 30;
			page.update();
			var boxes = @:privateAccess page.view.boxesOf(el);
			var resized = boxes[0];
			equals([resized.image.width, resized.image.pixels.getInt32(0)], [30, 0]);
		});
		#if (target.name == "hxmc")
		test("a canvas drawn on again after a frame: its new pixels drawn, not the last frame's", () -> {
			var page = new Page(100, 60, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<style>body { margin: 0 }</style><canvas id=c width=20 height=10 style="display:block"></canvas>';
			page.update();
			var el:helder.engine.dom.HTMLCanvasElement = cast page.document.getElementById("c");
			var ctx = el.getContext("2d");
			var soft = new helder.engine.ui.draw.soft.SoftCanvas();
			// (the page painted and drawn on the CPU, one soft canvas throughout: its images kept by version)
			function shown():Int {
				page.update();
				var list = new helder.engine.ui.draw.DisplayList();
				page.paint(list);
				soft.begin(100, 60, helder.core.Color.WHITE);
				list.replay(soft);
				// (the canvas at the page's corner: its middle)
				return soft.frame.pixels.getInt32((5 * 100 + 10) * 4);
			}
			ctx.fillStyle = "#ff0000";
			ctx.fillRect(0, 0, 20, 10);
			var red = shown();
			ctx.fillStyle = "#0000ff";
			ctx.fillRect(0, 0, 20, 10);
			equals([red, shown()], [0xFF0000FF, 0xFFFF0000]);
		});
		#end
		test("a skewed box's ink: the page as tall as what it holds, not its viewport (an infinite reach once)", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<span style="display:inline-block;transform:skew(12deg)">x</span><div style="height:900px"></div>';
			page.update();
			equals(@:privateAccess page.docHeight > 900, true);
		});
		test("a long document's boxes made in part: a display: none element's lookup keeps it so, one past the part makes the rest", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<div id=h style="display:none">h</div>' + [for (k in 0...3000) '<p>$k</p>'].join("") + '<p id=z>z</p>';
			page.update();
			var view = page.view, doc = page.document;
			equals(view.tree.partial, true);
			equals(view.boxesOf(doc.getElementById("h")).length, 0);
			equals(view.boxesOf(doc.head).length, 0);
			equals(view.tree.partial, true);
			equals(view.boxesOf(doc.getElementById("z")).length > 0, true);
			equals(view.tree.partial, false);
		});
		test("a scrollbar's thumb dragged stays under the pointer while a long document's layout grows it", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = [for (k in 0...3000) '<p>$k</p>'].join("");
			page.update();
			page.paint(new helder.engine.ui.draw.DisplayList());
			// (the thumb's start and length along the track now)
			function thumb():Array<Float> @:privateAccess {
				var art = page.scrollbarArt, t = helder.engine.ui.scroll.Scrollbars.track(art, false, 0, 0, page.width, page.height, page.docWidth, page.docHeight);
				var len = helder.engine.ui.scroll.Scrollbars.length(t[1], page.height, page.docHeight);
				return [helder.engine.ui.scroll.Scrollbars.start(t, len, page.scrollY, page.docHeight - page.height), len];
			}
			var x = page.width - 4, at = thumb(), y = at[0] + at[1] / 2;
			page.pointerDown(x, y, 0);
			page.pointerMove(x, y + 40);
			var grip = y + 40 - thumb()[0], before = @:privateAccess page.docHeight;
			page.view.finish();
			@:privateAccess page.measure();
			page.paint(new helder.engine.ui.draw.DisplayList());
			equals(@:privateAccess page.docHeight > before, true);
			equals(Math.abs(y + 40 - thumb()[0] - grip) < 0.5, true);
			page.pointerUp(x, y + 40, 0);
		});
		test("legacy alignment: a center's table and a div align=center's block centred, their text too", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<div style="width:300px"><center><table id=t width=100><tr><td>x</td></tr></table></center>'
				+ '<div align=center><div id=b style="width:100px;margin:0">y</div></div><table border=0><tr><td id=c>z</td></tr></table></div>';
			page.update();
			var host = page.document.host, at = id -> host.rects(page.document.getElementById(id))[0];
			equals([at("t")[0], at("b")[0]], [8.0 + 100, 8.0 + 100]);
			equals(host.computed(page.document.getElementById("c"), "border-top-style"), "none");
		});
		test("quirks mode's line height quirk: a line of an image alone as tall as the image", () -> {
			var doc = helder.engine.dom.Dom.parse('<body style="margin:0"><div id=d><img width=20 height=20></div><div id=e>x</div>');
			equals(doc.mode, helder.engine.dom.DocumentMode.Quirks);
			var page = new Page(400, 300, doc, null, @:privateAccess HtmlOpen.cascade);
			page.update();
			var host = page.document.host;
			equals(host.rects(doc.getElementById("d"))[0][3], 20.0);
			equals(host.rects(doc.getElementById("e"))[0][3] > 10, true);
		});
		test("quirks mode's line height quirk: a <br> has its line, but after an image", () -> {
			var doc = helder.engine.dom.Dom.parse('<body link=#ff4c4c><div id=a>x</div><div id=b><br></div><div id=c><b><br></b><br>x</div>'
				+ '<div id=d><img width=10 height=10><br></div><a id=e href=#>x</a>');
			var page = new Page(400, 300, doc, null, @:privateAccess HtmlOpen.cascade);
			page.update();
			var host = page.document.host, tall = id -> host.rects(doc.getElementById(id))[0][3];
			equals([tall("b"), tall("c"), tall("d")], [tall("a"), tall("a") * 3, 10.0]);
			equals(host.computed(doc.getElementById("e"), "color"), "rgb(255, 76, 76)");
		});
		test("the open world's presentational hints: an img's width and height attributes", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<img id=i width=53 height=9><table id=t width=120><tr><td>x</td></tr></table>';
			page.update();
			var host = page.document.host, img = page.document.getElementById("i"), t = page.document.getElementById("t");
			equals([host.rects(img)[0][2], host.rects(img)[0][3], host.rects(t)[0][2]], [53.0, 9.0, 120.0]);
		});
		test("an image decoded off the loop's thread: what the page draws again is its box, not all", () -> {
			var rgba = haxe.io.Bytes.alloc(3 * 2 * 4);
			rgba.fill(0, rgba.length, 255);
			var png = helder.web.image.png.PngEncoder.encode(rgba, 3, 2);
			var page = new Page(400, 300, null, {url: "https://x.test/", imageLater: (u, done) -> helder.engine.ui.box.ImageDecodes.start(png, done)}, @:privateAccess HtmlOpen.cascade);
			page.document.body.innerHTML = '<p>a</p><img id=i src="/a.png">';
			page.update();
			page.paint(new helder.engine.ui.draw.DisplayList());
			var loop = helder.core.async.Loop.current();
			loop.settle();
			loop.turn(0);
			var d = @:privateAccess page.pending;
			// (where there are no threads, decoded in place: nothing left to draw again)
			equals(d == null ? -1 : d.length, #if (target.threaded && hxmc.target != "wasm32-wasi") 4 #else 0 #end);
		});
		test("the open world's cascade: the document's own sheets, one inserted later, a grid", () -> {
			var page = new Page(300, 200, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			var style = doc.createElement("style");
			style.textContent = "p { color: rgb(0, 0, 255) } .g { display: grid; grid-template-columns: 100px 50px }";
			doc.head.append(style);
			var p = doc.createElement("p"), g = doc.createElement("div");
			p.textContent = "x";
			g.className = "g";
			for (k in 0...2) g.append(doc.createElement("span"));
			doc.body.append(p, g);
			page.update();
			inline function colour():String
				return StringTools.hex(page.view.styles.style(p).text.colour);
			var before = colour();
			var later = doc.createElement("style");
			later.textContent = "p { color: rgb(0, 128, 0) }";
			doc.head.append(later);
			page.update();
			var inserted = colour();
			later.textContent = "p { color: rgb(128, 0, 0) }";
			page.update();
			equals([before, inserted, colour()], ["FF0000FF", "FF008000", "FF800000"]);
			// (the grid's second track at 100px)
			equals(doc.host.rects(g.children.item(1))[0][0] - doc.host.rects(g)[0][0], 100.0);
		});

		test("closed-world lists: discs by depth, an ol's numbers from its start", () -> {
			// (the parts of HTML's user agent sheet its tags in markup install)
			CompiledStyles.part("ul");
			CompiledStyles.part("ol");
			CompiledStyles.part("li");
			// (what a list's tag in markup links)
			ListCounters.use();
			var page = new Page(300, 300, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			function el(tag:String, ?kids:Array<helder.engine.dom.Element>) {
				var e = doc.createElement(tag);
				if (kids != null) for (k in kids) e.append(k);
				return e;
			}
			var ol = el("ol", [el("li"), el("li")]);
			ol.setAttribute("start", "3");
			ol.setAttribute("type", "i");
			doc.body.append(el("ul", [el("li", [el("ul", [el("li")])])]), ol);
			page.update();
			var marks = [];
			function walk(b:Null<helder.engine.ui.box.Box>) {
				while (b != null) {
					if (b.markerPseudo() && b.first != null) marks.push(StringTools.trim(b.first.text));
					walk(b.first);
					b = b.next;
				}
			}
			walk(page.view.tree.root);
			equals(marks.join(" "), "\u2022 \u25E6 iii. iv.");
		});

		test("a module's classes, one under another, styled without the cascade", () -> {
			final m = helder.engine.css.CssModule.load("helder/engine/css/test-modules/list.module.css");
			var page = new Page(300, 300);
			var doc = page.document;
			function el(c:String, ?kids:Array<helder.engine.dom.Element>) {
				var e = doc.createElement("div");
				e.className = c;
				if (kids != null) for (k in kids) e.append(k);
				return e;
			}
			var item = el(m.item), loose = el(m.item), icon = el(m.icon), row = el(m.row, [icon]);
			doc.body.append(el(m.list, [el(m.box, [item])]), loose, row);
			page.update();
			function size(e:helder.engine.dom.Element) {
				var v = page.view, id = v.fragmentOf(v.boxesOf(e)[0]);
				return v.fragments.height(id) + "x" + v.fragments.width(id);
			}
			var before = [size(item).split("x")[0], size(loose).split("x")[0], size(icon)];
			row.setState(helder.engine.dom.ElementState.HOVER, true);
			page.update();
			equals(before.concat([size(icon)]), ["30", "0", "10x10", "10x50"]);
		});

		test("a closed world's table: its cells side by side in a row, no cascade", () -> {
			// (what a table's tag in markup links)
			helder.engine.ui.flow.TableFlow.use();
			// (styled as a closed world is, whatever earlier tests opened)
			var page = new Page(300, 300, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var table = doc.createElement("table"), tr = doc.createElement("tr"), a = doc.createElement("td"), b = doc.createElement("td");
			a.textContent = "first";
			b.textContent = "second";
			tr.append(a, b);
			table.append(tr);
			doc.body.append(table);
			page.update();
			var v = page.view;
			function at(e:helder.engine.dom.Element) {
				var id = v.fragmentOf(v.boxesOf(e)[0]), p = v.fragments.absolute(id);
				return [p.x, p.y];
			}
			var pa = at(a), pb = at(b);
			equals([pb[0] > pa[0] + 20 ? 1 : 0, pb[1] == pa[1] ? 1 : 0, Std.isOfType(v.styles, CompiledStyles) ? 1 : 0], [1, 1, 1]);
		});

		test("a closed world's dialog and popover: no box until open, then one", () -> {
			// (the parts of HTML's user agent sheet its tags in markup install)
			CompiledStyles.part("dialog");
			CompiledStyles.part("div");
			var page = new Page(300, 300, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var d = doc.createElement("dialog"), p = doc.createElement("div");
			d.textContent = "hi";
			p.setAttribute("popover", "");
			p.textContent = "pop";
			doc.body.append(d, p);
			page.update();
			var before = [page.view.boxesOf(d).length, page.view.boxesOf(p).length];
			d.setAttribute("open", "");
			p.setState(helder.engine.dom.ElementState.POPOVER_OPEN, true);
			page.update();
			equals(before.concat([page.view.boxesOf(d).length > 0 ? 1 : 0, page.view.boxesOf(p).length > 0 ? 1 : 0]), [0, 0, 1, 1]);
		});

		test("Tab passes over what is inert", () -> {
			var page = new Page(300, 300, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var a = doc.createElement("button"), b = doc.createElement("button"), c = doc.createElement("button");
			b.setAttribute("inert", "");
			doc.body.append(a, b, c);
			page.update();
			page.keyDown(Key.TAB, 0);
			page.keyDown(Key.TAB, 0);
			equals(page.focused == c, true);
		});

		test("a text field: focused by Tab, typed into, moved in, cut and pasted, its input events", () -> {
			var page = new Page(300, 100, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var input:helder.engine.dom.HTMLInputElement = cast helder.engine.ui.controls.TextControl.attach(doc.createElement("input"));
			var inputs = 0;
			input.addEventListener("input", _ -> inputs++);
			doc.body.append(input);
			var clip = new ClipboardHost.MemoryClipboard();
			page.clipboard = clip;
			page.update();
			page.keyDown(Key.TAB, 0);
			page.textInput("hi");
			page.keyDown(Key.LEFT, 0);
			page.textInput("X");
			var typed = input.value;
			page.keyDown("a".code, helder.core.input.Mods.META);
			page.keyDown("x".code, helder.core.input.Mods.META);
			var cut = [input.value, clip.text];
			page.keyDown("v".code, helder.core.input.Mods.META);
			page.keyDown("v".code, helder.core.input.Mods.META);
			equals([typed, cut[0], cut[1], input.value, Std.string(inputs)], ["hXi", "", "hXi", "hXihXi", "5"]);
		});

		test("a right-click's contextmenu: prevented, no menu; a field it was at focused and edited from the menu", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(300, 100);
			var doc = page.document;
			var input:helder.engine.dom.HTMLInputElement = cast helder.engine.ui.controls.TextControl.attach(doc.createElement("input"));
			input.setAttribute("style", "display:block;width:200px;height:30px");
			var block = doc.createElement("div");
			block.setAttribute("style", "height:40px");
			doc.body.append(input, block);
			var clip = new ClipboardHost.MemoryClipboard();
			page.clipboard = clip;
			page.update();
			var types = [];
			block.addEventListener("contextmenu", e -> {
				types.push(e.type + ":" + (cast e : helder.engine.dom.MouseEvent).button);
				e.preventDefault();
			});
			var shown = page.contextMenu(20, 50);
			var at = page.contextMenu(20, 10);
			page.textInput("hi");
			page.edit("selectAll");
			page.edit("copy");
			page.edit("paste");
			equals([Std.string(shown), at?.localName, types.join(","), doc.activeElement?.localName, clip.text, input.value], ["null", "input", "contextmenu:2", "input", "hi", "hi"]);
		});

		test("a checkbox toggled by Space, a radio's group checked one at a time, their change events", () -> {
			var page = new Page(300, 100, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			function input(type:String, ?name:String):helder.engine.dom.HTMLInputElement {
				var e = doc.createElement("input");
				e.setAttribute("type", type);
				if (name != null) e.setAttribute("name", name);
				return cast helder.engine.ui.controls.TextControl.attach(e);
			}
			var box = input("checkbox"), a = input("radio", "g"), b = input("radio", "g");
			var changes = 0;
			doc.body.addEventListener("change", _ -> changes++);
			doc.body.append(box, a, b);
			page.update();
			page.keyDown(Key.TAB, 0);
			page.keyDown(Key.SPACE, 0);
			var ticked = box.checked;
			page.keyDown(Key.TAB, 0);
			page.keyDown(Key.SPACE, 0);
			page.keyDown(Key.TAB, 0);
			page.keyDown(Key.SPACE, 0);
			equals([ticked, a.checked, b.checked], [true, false, true]);
			equals(changes, 3);
		});

		test("a select: opened by Space, its options in a popover, Down and Enter choosing, change", () -> {
			var page = new Page(300, 200, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var sel:helder.engine.dom.HTMLSelectElement = cast helder.engine.ui.controls.SelectControl.attach(doc.createElement("select"));
			for (t in ["one", "two", "three"]) {
				var o = doc.createElement("option");
				o.textContent = t;
				sel.append(o);
			}
			var changes = 0;
			sel.addEventListener("change", _ -> changes++);
			doc.body.append(sel);
			page.update();
			page.keyDown(Key.TAB, 0);
			page.keyDown(Key.SPACE, 0);
			var popup = helder.engine.ui.controls.SelectControl.of(sel).popup;
			var rows = popup == null ? 0 : popup.childNodes.length;
			page.keyDown(Key.DOWN, 0);
			page.keyDown(Key.ENTER, 0);
			equals([Std.string(rows), sel.value, Std.string(changes), Std.string(helder.engine.ui.controls.SelectControl.of(sel).popup == null)], ["3", "two", "1", "true"]);
		});

		test("details: its content hidden until open, a summary's click opening it, its marker turned", () -> {
			// (the parts of HTML's user agent sheet its tags in markup install)
			CompiledStyles.part("details");
			CompiledStyles.part("summary");
			CompiledStyles.part("p");
			ListCounters.use();
			var page = new Page(300, 200, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var d = doc.createElement("details"), sum = doc.createElement("summary"), body = doc.createElement("p");
			sum.textContent = "More";
			body.textContent = "Hidden";
			d.append(sum, body);
			doc.body.append(d);
			page.update();
			function marker():String {
				var found = "";
				function walk(b:Null<helder.engine.ui.box.Box>) {
					while (b != null) {
						if (b.markerPseudo() && b.first != null) found = StringTools.trim(b.first.text);
						walk(b.first);
						b = b.next;
					}
				}
				walk(page.view.tree.root);
				return found;
			}
			var before = [Std.string(page.view.boxesOf(body).length), marker()];
			page.keyDown(Key.TAB, 0);
			page.keyDown(Key.ENTER, 0);
			page.update();
			equals(before.concat([Std.string(page.view.boxesOf(body).length), marker()]), ["0", "\u25B8", "1", "\u25BE"]);
		});

		test("a label's click checks its checkbox, by for or around it", () -> {
			var page = new Page(300, 100, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			function check(id:Null<String>):helder.engine.dom.HTMLInputElement {
				var e = doc.createElement("input");
				e.setAttribute("type", "checkbox");
				if (id != null) e.id = id;
				return cast helder.engine.ui.controls.TextControl.attach(e);
			}
			var a = check("a"), b = check(null);
			var la = doc.createElement("label"), lb = doc.createElement("label");
			la.setAttribute("for", "a");
			la.textContent = "A";
			lb.append(b, doc.createTextNode("B"));
			doc.body.append(a, la, lb);
			page.update();
			// (a click's activation: the DOM's, as the page dispatches it)
			for (l in [la, lb]) helder.engine.ui.box.DomInput.fire(l, new helder.engine.dom.MouseEvent("click", {bubbles: true, cancelable: true}));
			equals([a.checked, b.checked], [true, true]);
		});

		test("a module's list-style none, overflow-x and vertical-align held without the cascade", () -> {
			// (the parts of HTML's user agent sheet its tags in markup install)
			CompiledStyles.part("ul");
			CompiledStyles.part("li");
			CompiledStyles.part("div");
			final m = helder.engine.css.CssModule.load("helder/engine/css/test-modules/more.module.css");
			ListCounters.use();
			var page = new Page(300, 200, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var ul = doc.createElement("ul"), li = doc.createElement("li"), box = doc.createElement("div");
			ul.className = m.plain;
			li.textContent = "x";
			li.className = m.item;
			ul.append(li);
			box.className = m.wide;
			doc.body.append(ul, box);
			page.update();
			var marks = 0;
			function walk(b:Null<helder.engine.ui.box.Box>) {
				while (b != null) {
					if (b.markerPseudo()) marks++;
					walk(b.first);
					b = b.next;
				}
			}
			walk(page.view.tree.root);
			var s = page.view.styles.style(box);
			equals([Std.string(marks), s.overflowX, s.overflowY, StringTools.hex(page.view.styles.style(li).text.colour)], ["0", "auto", "hidden", "FFFF0000"]);
		});

		// (ported from main's tests/ui/UiCheck.hx trackpad(), onto the page: its viewport and a scroll container)
		test("a trackpad as macOS's views take it: latched, stretched, sprung back, momentum replayed and bouncing", () -> {
			var time = 100.0, was = Page.now;
			Page.now = () -> time;
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			page.elastic = true;
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var row = doc.createElement("div"), tall = doc.createElement("div");
			row.setAttribute("style", "height:40px;overflow:scroll;display:flex");
			for (i in 0...3) {
				var c = doc.createElement("div");
				c.setAttribute("style", "width:100px;height:40px;flex-shrink:0");
				row.append(c);
			}
			tall.setAttribute("style", "height:300px");
			doc.body.append(row, tall);
			page.update();
			function rowX():Float
				return (page.view.scrolls.get(row) ?? [0.0, 0.0])[0];
			function wheel(dy:Float, phase:Int, momentum = 0, dx = 0.0, y = 20.0)
				page.wheel(50, y, dx, dy, false, 0, phase, momentum, time);
			function frames(seconds:Float) {
				var end = time + seconds;
				while (time < end) {
					time += 1 / 120;
					Clock.tick(time);
				}
			}
			var out = [];
			// (a vertical gesture over the row: the page's, the row cannot move that way)
			wheel(0, 1);
			wheel(30, 2);
			out.push(page.scrollY == 30 && rowX() == 0);
			// (sideways in the same gesture: still the page's, which cannot: nothing)
			wheel(0, 2, 0, 50);
			out.push(rowX() == 0);
			wheel(0, 3);
			// (past the start: from 30, 100 up, 70 past the start of a 100-point view: AppKit's curve and trackpad coefficient, 4.99)
			time += 1;
			wheel(0, 1);
			wheel(-100, 2);
			var s = page.scrollY;
			out.push(Math.abs(s + 4.988) < 0.01);
			time += 0.2;
			wheel(0, 3);
			frames(0.1);
			out.push(page.scrollY > s && page.scrollY < 0);
			frames(1);
			out.push(page.scrollY == 0);
			// (a vertical swipe drifting sideways: no sideways stretch where nothing scrolls that way; none under 10 points)
			time += 1;
			wheel(0, 1);
			wheel(-6, 2, 0, -3);
			out.push(page.scrollX == 0 && page.scrollY == 0);
			wheel(0, 3);
			frames(1);
			// (a fling: the momentum's deltas replayed between the frames, all of them in the end)
			time += 1;
			wheel(0, 1);
			wheel(10, 2, 0, 0, 80);
			time += 0.01;
			wheel(10, 2, 0, 0, 80);
			wheel(0, 3);
			for (i in 0...6) {
				wheel(8, 0, i == 0 ? 1 : 2, 0, 80);
				frames(1 / 60);
			}
			wheel(0, 0, 3);
			frames(0.2);
			out.push(Math.abs(page.scrollY - 68) < 0.01);
			// (a fling into the end: a bounce past it, back at the end after)
			time += 1;
			wheel(0, 1);
			wheel(60, 2, 0, 0, 80);
			time += 0.01;
			wheel(60, 2, 0, 0, 80);
			wheel(0, 3);
			var past = 0.0;
			for (i in 0...10) {
				wheel(40, 0, i == 0 ? 1 : 2, 0, 80);
				frames(1 / 60);
				past = Math.max(past, page.scrollY - 240);
			}
			wheel(0, 0, 3);
			frames(1.5);
			out.push(past > 0 && page.scrollY == 240);
			// (Linux's touchpads, GTK's kinetic glide: no Began, Changed moves, Ended at the fingers' lift; v / 4 on)
			page.elastic = false;
			page.kinetic = true;
			page.scrollTo(0, 0);
			time += 1;
			for (i in 0...5) {
				wheel(10, 2);
				time += 0.02;
			}
			wheel(0, 3);
			var lifted = page.scrollY;
			frames(3);
			out.push(lifted == 50 && Math.abs(page.scrollY - 175) < 1.5);
			// (a glide into the end bouncing past it, back at the end)
			time += 1;
			for (i in 0...5) {
				wheel(15, 2);
				time += 0.01;
			}
			wheel(0, 3);
			var top = 0.0;
			for (i in 0...120) {
				time += 1 / 120;
				Clock.tick(time);
				top = Math.max(top, page.scrollY);
			}
			out.push(top > 240 && page.scrollY == 240);
			Page.now = was;
			equals(out, [true, true, true, true, true, true, true, true, true, true]);
		});

		// (a gesture over a scroll container that can move its way: the container's, nested ones included)
		test("a trackpad over a scroll container: latched to it, stretched at its end, the page left still", () -> {
			var time = 100.0, was = Page.now;
			Page.now = () -> time;
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			page.elastic = true;
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var box = doc.createElement("div"), inner = doc.createElement("div"), tall = doc.createElement("div");
			box.setAttribute("style", "height:50px;overflow:auto");
			inner.setAttribute("style", "height:150px");
			tall.setAttribute("style", "height:300px");
			box.append(inner);
			doc.body.append(box, tall);
			page.update();
			function boxY():Float
				return (page.view.scrolls.get(box) ?? [0.0, 0.0])[1];
			page.wheel(50, 20, 0, 0, false, 0, 1, 0, time);
			page.wheel(50, 20, 0, 40, false, 0, 2, 0, time);
			var moved = boxY();
			page.wheel(50, 20, 0, 200, false, 0, 2, 0, time);
			var stretched = boxY();
			Page.now = was;
			equals([moved, page.scrollY, stretched > 100 ? 1 : 0], [40, 0, 1]);
		});

		test("an input method at a text field: its composition's events, its edits around the caret, its kind", () -> {
			var page = new Page(300, 100, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var input:helder.engine.dom.HTMLInputElement = cast helder.engine.ui.controls.TextControl.attach(doc.createElement("input"));
			input.setAttribute("type", "email");
			input.setAttribute("enterkeyhint", "send");
			var events = [];
			for (t in ["compositionstart", "compositionupdate", "compositionend"]) input.addEventListener(t, e -> events.push(t + ":" + (cast e : helder.engine.dom.CompositionEvent).data));
			doc.body.append(input);
			page.update();
			page.keyDown(Key.TAB, 0);
			page.composition("ni", 2);
			page.composition("\u306B", 1);
			page.textInput("\u306B");
			page.textInput("ce");
			page.replaceText(0, 1, "N");
			page.selectText(1, 2);
			var k = helder.app.ui.TextInput.kindOf(input, false);
			equals([events.join(" "), input.value, input.selectionStart + "-" + input.selectionEnd, k.keyboard, k.enter, Std.string(k.autocorrect)],
				["compositionstart: compositionupdate:ni compositionupdate:\u306B compositionend:\u306B", "Nce", "1-2", "email", "send", "false"]);
		});

		// (ported from main's TouchScroll: a drag past the slop scrolls, its press cancelled, let go it glides on)
		test("a finger's drag scrolls past its slop, no click, a glide after", () -> {
			var time = 100.0, was = Page.now;
			Page.now = () -> time;
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var tall = doc.createElement("div");
			tall.setAttribute("style", "height:600px");
			doc.body.append(tall);
			var clicks = 0, cancels = 0;
			tall.addEventListener("click", _ -> clicks++);
			tall.addEventListener("pointercancel", _ -> cancels++);
			page.update();
			page.pointerDown(50, 80, 1, 7, Touch);
			page.pointerMove(50, 75, 7);
			var still = page.scrollY;
			for (i in 0...5) {
				time += 0.016;
				page.pointerMove(50, 75 - (i + 1) * 10, 7);
			}
			var dragged = page.scrollY;
			page.pointerUp(50, 25, 1, 7);
			for (i in 0...60) {
				time += 1 / 60;
				Clock.tick(time);
			}
			Page.now = was;
			equals([Std.string(still), Std.string(dragged), Std.string(page.scrollY > dragged + 50), Std.string(clicks), Std.string(cancels)], ["0", "55", "true", "0", "1"]);
		});

		// (ported from main's Stretch: Android 12's stretch past an end, sprung back)
		test("Android's stretch: a drag past the start stretches the viewport, let go it springs back", () -> {
			var time = 100.0, was = Page.now;
			Page.now = () -> time;
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var tall = page.document.createElement("div");
			tall.setAttribute("style", "height:600px");
			page.document.body.append(tall);
			page.update();
			var st = new helder.platform.android.Stretch(page), vp = @:privateAccess page.viewport;
			st.drag(50, 50, 0, -40);
			var s = st.of(vp, false);
			st.release(0);
			for (i in 0...120) {
				time += 1 / 60;
				Clock.tick(time);
			}
			Page.now = was;
			equals([Std.string(s < 0 && s > -0.032), Std.string(page.scrollY), Std.string(st.of(vp, false))], ["true", "0", "0"]);
		});

		// (Pointer Events' touch-action: what a finger may pan, its element's and its ancestors' up to the scroller)
		test("touch-action: none keeps the finger (a click), pan-x no vertical scroll, pan-y and manipulation scroll", () -> {
			HtmlRenderer.styleValue(null);
			function drag(action:Null<String>):Array<String> {
				var time = 100.0, was = Page.now;
				Page.now = () -> time;
				var page = new Page(200, 100);
				var doc = page.document;
				doc.body.setAttribute("style", "margin:0");
				var tall = doc.createElement("div"), pad = doc.createElement("div");
				tall.setAttribute("style", "height:600px");
				pad.setAttribute("style", "height:80px" + (action == null ? "" : ";touch-action:" + action));
				tall.append(pad);
				doc.body.append(tall);
				var clicks = 0, cancel = "", downId = -1;
				pad.addEventListener("pointerdown", e -> downId = (cast e : helder.engine.dom.PointerEvent).pointerId);
				pad.addEventListener("click", _ -> clicks++);
				pad.addEventListener("pointercancel", e -> cancel = (cast e : helder.engine.dom.PointerEvent).pointerType + ":" + (cast e : helder.engine.dom.PointerEvent).pointerId);
				page.update();
				page.pointerDown(50, 70, 1, 9, Touch);
				for (i in 0...4) {
					time += 0.016;
					page.pointerMove(50, 70 - (i + 1) * 10, 9);
				}
				page.pointerUp(50, 30, 1, 9);
				var y = page.scrollY;
				// (its glide run out: nothing left on the clock)
				for (i in 0...300) Clock.tick(time += 1 / 60);
				Page.now = was;
				return [Std.string(y), Std.string(clicks), cancel == "" ? "" : cancel + (cancel == "touch:" + downId ? " as down" : " not as down")];
			}
			equals([drag("none"), drag("pan-x"), drag("pan-y"), drag("manipulation"), drag(null)],
				[["0", "1", ""], ["0", "1", ""], ["40", "0", "touch:10 as down"], ["40", "0", "touch:10 as down"], ["40", "0", "touch:10 as down"]]);
		});

		test("touch-action from a CSS module, without the cascade", () -> {
			final m = helder.engine.css.CssModule.load("helder/engine/css/test-modules/touch.module.css");
			var page = new Page(200, 100, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			var a = doc.createElement("div"), b = doc.createElement("div");
			a.className = m.still;
			b.className = m.side;
			doc.body.append(a, b);
			page.update();
			equals([page.view.styles.style(a).rare.touchAction, page.view.styles.style(b).rare.touchAction], ["none", "pan-x"]);
		});

		// (ported from main's Ui.scrollViews: what the browser's own scroll views take, web.Scroll's)
		test("scroll views: the viewport and a scroll container, its box, its content, its parent; a native scroll moves it", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var top = doc.createElement("div"), box = doc.createElement("div"), inner = doc.createElement("div"), tall = doc.createElement("div");
			top.setAttribute("style", "height:20px");
			box.setAttribute("style", "height:50px;overflow:auto");
			inner.setAttribute("style", "height:150px");
			tall.setAttribute("style", "height:300px");
			box.append(inner);
			doc.body.append(top, box, tall);
			page.update();
			var views = page.scrollViews(), v = views[1];
			page.nativeScrolled(v.node, 0, 30);
			var after = page.scrollViews()[1];
			equals([Std.string(views.length), Std.string(v.y), Std.string(v.height), Std.string(v.contentHeight), Std.string(v.parent == views[0]),
				Std.string(v.scrollsY), Std.string(after.offsetY), Std.string(views[0].contentHeight)], ["2", "20", "50", "150", "true", "true", "30", "370"]);
		});

		// (ported from main's Scrolling.begins: whose a platform's drag is, iOS's UIScrollViews' pans)
		test("a platform's drag is the nearest scroller's that can move that way, none under touch-action: none", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var box = doc.createElement("div"), inner = doc.createElement("div"), still = doc.createElement("div"), tall = doc.createElement("div");
			box.setAttribute("style", "height:50px;overflow:auto");
			inner.setAttribute("style", "height:150px");
			still.setAttribute("style", "height:40px;touch-action:none");
			tall.setAttribute("style", "height:300px");
			box.append(inner);
			doc.body.append(box, still, tall);
			page.update();
			var views = page.scrollViews(), vp = views[0].node, inBox = views[1].node;
			equals([page.nativeBegins(inBox, 50, 20, 0, 10), page.nativeBegins(vp, 50, 20, 0, 10), page.nativeBegins(vp, 50, 95, 0, 10),
				page.nativeBegins(vp, 50, 70, 0, 10)], [true, false, true, false]);
		});

		// (CSSOM View's scrollIntoView through the document's host, and main's keyboard reveal on it)
		test("scrollIntoView: an element's top at the viewport's, nearest in its scroll container, above a keyboard", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var box = doc.createElement("div"), deep = doc.createElement("div"), far = doc.createElement("div"), field = doc.createElement("div");
			box.setAttribute("style", "height:50px;overflow:auto");
			deep.setAttribute("style", "height:20px;margin-top:100px");
			box.append(deep);
			far.setAttribute("style", "height:300px");
			field.setAttribute("style", "height:20px");
			var after = doc.createElement("div");
			after.setAttribute("style", "height:300px");
			doc.body.append(box, far, field, after);
			page.update();
			field.scrollIntoView();
			var top = page.scrollY;
			deep.scrollIntoView({block: "nearest", "inline": "nearest"});
			var inBox = (page.view.scrolls.get(box) ?? [0.0, 0.0])[1];
			page.scrollTo(0, 0);
			// (a keyboard 60 high over the 100-point window: the field 16 points clear above it)
			page.scrollIntoView(field, "nearest", 0, 16, 40);
			equals([top, inBox, page.scrollY], [350, 70, 334]);
		});

		test("an eased wheel glides: under way, then there", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var tall = page.document.createElement("div");
			tall.setAttribute("style", "height:500px");
			page.document.body.append(tall);
			page.update();
			page.wheel(50, 50, 0, 120, true);
			var still = page.scrollY;
			Clock.tick(1);
			Clock.tick(1.1);
			var mid = page.scrollY;
			Clock.tick(2);
			equals([still, mid > 0 && mid < 120 ? 1 : 0, page.scrollY], [0, 1, 120]);
		});

		test("a mouse's wheel from the window, html and body with overflow set (Wikipedia's): the viewport glides", () -> {
			var page = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document, style = doc.createElement("style");
			style.textContent = "html { overflow-y: scroll } body { overflow: visible auto; margin: 0 } div { height: 500px }";
			doc.head.append(style);
			doc.body.append(doc.createElement("div"));
			page.update();
			var e = new helder.core.input.Event();
			e.kind = Scroll;
			e.x = 50;
			e.y = 50;
			e.deltaY = 120;
			e.eased = true;
			PageEvents.deliver(page, e, 1);
			Clock.tick(1);
			Clock.tick(2);
			equals(page.scrollY, 120.0);
		});

		// (main's UiCheck "scroll" on the viewport: a track from y 2 of 96 points at x 92, its thumb 96 * 100 / 300 = 32)
		function bars():Page {
			HtmlRenderer.styleValue(null);
			var page = new Page(100, 100);
			var tall = page.document.createElement("div");
			tall.setAttribute("style", "height:300px");
			page.document.body.setAttribute("style", "margin:0");
			page.document.body.append(tall);
			page.update();
			return page;
		}
		test("a scrollbar: its thumb dragged, the drag clamped, a press on its track paging, the presses its", () -> {
			var page = bars(), clicks = 0;
			page.document.body.addEventListener("click", _ -> clicks++);
			page.pointerDown(95, 10, 1);
			page.pointerMove(95, 42);
			var dragged = page.scrollY;
			page.pointerMove(95, 500);
			var clamped = page.scrollY;
			page.pointerMove(95, 42);
			page.pointerUp(95, 42, 1);
			page.pointerDown(95, 90, 1);
			page.pointerUp(95, 90, 1);
			var paged = page.scrollY;
			page.pointerDown(95, 5, 1);
			page.pointerUp(95, 5, 1);
			equals([dragged, clamped, paged, page.scrollY, clicks], [100.0, 200.0, 200.0, 100.0, 0]);
		});
		test("a scrollbar's gutter takes the press across its width (11 points), not past it", () -> {
			var page = bars();
			page.pointerDown(89, 90, 1);
			page.pointerUp(89, 90, 1);
			var gutter = page.scrollY;
			page.pointerDown(88, 90, 1);
			page.pointerUp(88, 90, 1);
			equals([gutter, page.scrollY], [100.0, 100.0]);
		});
		test("Option and a press on the track: the thumb's middle there, dragged on from it", () -> {
			var page = bars();
			page.pointerDown(95, 50, 1, 0, Mouse, 1.0, -1.0, helder.core.input.Mods.ALT);
			var jumped = page.scrollY;
			page.pointerMove(95, 58);
			page.pointerUp(95, 58, 1);
			// ((50 - 16 - 2) / 64 * 200, then 8 points of drag at 200 / 64 a point)
			equals([jumped, page.scrollY], [100.0, 125.0]);
		});
		test("the pointer over a scrollbar: shown, a frame asked for; gone from it, faded later", () -> {
			var page = bars();
			page.pointerMove(50, 50);
			page.paint(new helder.engine.ui.draw.DisplayList());
			page.pointerMove(96, 50);
			var asked = page.needsFrame, over = @:privateAccess page.barKey == page;
			page.pointerMove(50, 50);
			equals([asked, over, @:privateAccess page.barKey == null], [true, true, true]);
		});

		test("position: fixed: after a scroll painted and hit at the same place in the window", () -> {
			var page = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			doc.body.innerHTML = '<div id=bar style="position:fixed;top:10px;left:0;width:200px;height:20px;background:red"></div><div style="height:1000px"></div>';
			var c = new Reds();
			page.update();
			page.paint(c);
			var before = c.ys.join(",");
			page.scrollTo(0, 300);
			page.update();
			c.ys.resize(0);
			page.paint(c);
			var hit = @:privateAccess page.at(50, 15);
			equals([before, c.ys.join(","), (cast hit.node : helder.engine.dom.Element).id], ["10", "10", "bar"]);
		});
		slow("position: fixed at the top of a long document, its element last in it (a browser's toolbar): painted with its text however far down", () -> {
			var page = new Page(400, 300, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			doc.body.innerHTML = [for (k in 0...30000) '<p>paragraph $k</p>'].join("")
				+ '<div style="position:fixed;top:0;left:0;right:0;height:40px;background:red;color:red">bar</div>';
			page.update();
			var c = new Reds(), seen = [];
			function at(y:Float) {
				page.scrollTo(0, y);
				page.update();
				c.ys.resize(0);
				c.texts.resize(0);
				page.paint(c);
				seen.push('$y: ${c.ys.indexOf(0) >= 0} ${c.texts.length > 0}');
			}
			for (y in [0.0, 1500, 3000, 20000]) at(y);
			var tasks = helder.core.async.Idle.tasks, t0 = haxe.Timer.stamp();
			while (page.view.partial && haxe.Timer.stamp() - t0 < 20)
				for (t in tasks.copy()) if (!t()) tasks.remove(t);
			for (y in [3000.0, 200000, 600000, 0]) at(y);
			equals(seen, [for (y in [0.0, 1500, 3000, 20000, 3000, 200000, 600000, 0]) '$y: true true']);
		});
		test("position: sticky on a scroll container (Wikipedia's pinned menus): its boxes one layer, painted where it sticks", () -> {
			var page = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			doc.body.innerHTML = '<div style="height:50px"></div><div style="position:sticky;top:0;overflow-y:auto;max-height:40px"><div style="height:20px;background:red"></div><div style="height:100px"></div></div><div style="height:1000px"></div>';
			var c = new Reds();
			page.update();
			page.scrollTo(0, 300);
			page.update();
			page.paint(c);
			equals(c.ys.join(","), "0");
		});
		test("position: sticky: headers in a scrolled list where CSS puts them, painted and hit (main's sticky headers)", () -> {
			var page = new Page(300, 200, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var sections = [for (i in 0...6) '<section><h2 id=h$i style="position:sticky;top:0;height:24px;margin:0;background:red"></h2>'
				+ [for (_ in 0...5) '<div style="height:30px"></div>'].join("") + '</section>'].join("");
			doc.body.innerHTML = '<div id=list style="overflow:auto;height:200px;padding:4px">$sections</div>';
			page.update();
			var c = new Reds(), out = [], wants = [];
			for (y in [0.0, 50, 170, 300, 520]) {
				var list = doc.getElementById("list");
				@:privateAccess page.scrolled(helder.engine.ui.box.Box.scrollKey(page.view.boxesOf(list)[0]), 0, y);
				page.update();
				c.ys.resize(0);
				page.paint(c);
				// (each header where its section is, its top at the list's (4 of padding) while it is in view, pushed up at its end)
				var expected = [for (i in 0...6) {
					var top = 4 + i * 174.0, end = top + 174 - 24;
					Math.max(top, Math.min(end, y + 4)) - y;
				}];
				var shown = [for (v in c.ys) if (v > -24 && v < 204) v];
				var want = [for (v in expected) if (v > -24 && v < 204) v];
				var hit = @:privateAccess page.at(10, 10), id = hit == null ? null : (cast hit.node : helder.engine.dom.Element).id;
				var under = [for (i in 0...6) if (expected[i] <= 10 && expected[i] + 24 > 10) 'h$i'];
				out.push('${shown.join(",")} $id');
				wants.push('${want.join(",")} ${under[under.length - 1]}');
			}
			equals(out, wants);
		});
		test("a scroll container's content its own layer: scrolled, moved, not recorded again", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var doc = page.document;
			var box = doc.createElement("div");
			box.setAttribute("style", "overflow:auto;height:60px;margin:0");
			var red = doc.createElement("div");
			red.setAttribute("style", "height:20px;margin-top:40px;background:red");
			var tall = doc.createElement("div");
			tall.setAttribute("style", "height:300px");
			box.append(red, tall);
			doc.body.setAttribute("style", "margin:0");
			doc.body.append(box);
			var c = new Reds();
			page.update();
			page.paint(c);
			var before = c.ys.join(","), thumb = c.thumbs.join(",");
			page.wheel(50, 30, 0, 30);
			page.update();
			c.ys.resize(0);
			c.thumbs.resize(0);
			page.paint(c);
			equals([before, c.ys.join(","), Std.string(@:privateAccess page.stale)], ["40", "10", "false"]);
			// (its thumb: none until it moves, then 60 of 360 seen, 20 at least, 30 of 300 down on its track from 2 of 56)
			equals([thumb, c.thumbs.join(",")], ["", "5.6"]);
		});

		test("a press after a drag from the same place is no second click", () -> {
			var editor = Page.editor;
			Page.editor = new NoEditing();
			var page = new Page(300, 120, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.setAttribute("style", "margin:0;font-size:16px;line-height:20px");
			page.document.body.innerHTML = "one two three";
			page.update();
			function drag():String {
				page.pointerDown(2, 10, 1);
				page.pointerMove(250, 10);
				page.pointerUp(250, 10, 1);
				return page.selectedText();
			}
			equals([drag(), drag()], ["one two three", "one two three"]);
			page.dispose();
			Page.editor = editor;
		});

		test("user-select: none prevents drag selection, and pointerLeave/resize clear stale selection anchor", () -> {
			var page = new Page(300, 120, null, null, @:privateAccess HtmlOpen.cascade);
			page.document.body.setAttribute("style", "margin:0;font-size:16px;line-height:20px");
			page.document.body.innerHTML = '<div id="no" style="user-select:none"><span>no select here</span></div><div id="yes">selectable text</div>';
			page.update();

			// dragging inside user-select: none (even on a child span with auto) does not select
			page.pointerDown(5, 10, 1);
			page.pointerMove(100, 10);
			equals(page.selection == null, true);
			page.pointerUp(100, 10, 1);

			// dragging inside selectable text selects
			page.pointerDown(5, 30, 1);
			page.pointerMove(100, 30);
			equals(page.selection != null, true);
			page.pointerUp(100, 30, 1);

			// pointerLeave clears anchor so subsequent move does not start a stale selection
			page.pointerDown(5, 30, 1);
			page.pointerLeave();
			page.pointerMove(100, 30);
			equals(page.selection == null, true);
			page.pointerUp(100, 30, 1);

			// resize clears anchor so subsequent move does not start a stale selection
			page.pointerDown(5, 30, 1);
			page.resize(320, 120);
			page.pointerMove(100, 30);
			equals(page.selection == null, true);
			page.pointerUp(100, 30, 1);
		});

		test("wheel forwards to ReplacedContent and stops page scroll when taken", () -> {
			var page = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			doc.body.setAttribute("style", "margin:0");
			var host = doc.createElement("div");
			host.setAttribute("style", "width:100px;height:60px");
			var tall = doc.createElement("div");
			tall.setAttribute("style", "height:500px");
			doc.body.append(host, tall);
			var rc = new WheelStub(true);
			helder.engine.ui.box.ReplacedContent.set(host, rc);
			page.update();

			// taken by ReplacedContent: receives document coords & deltas, viewport does not scroll
			page.wheel(25, 30, 4, 40, true, 2, 1, 0);
			equals([Std.string(rc.calls), Std.string(rc.lastX), Std.string(rc.lastY), Std.string(rc.lastDx), Std.string(rc.lastDy), Std.string(page.scrollY)],
				["1", "25", "30", "4", "40", "0"]);

			// not taken by ReplacedContent: falls through to viewport scroll
			rc.take = false;
			page.wheel(25, 30, 0, 50);
			equals([Std.string(rc.calls), Std.string(page.scrollY)], ["2", "50"]);
		});

		test("dark-page scrollbar uses light art/fallback even when OS is light mode, and vice versa", () -> {
			// Dark page (#0d1117) on light-mode OS (page.dark = false)
			var darkPage = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			darkPage.dark = false;
			darkPage.document.body.setAttribute("style", "margin:0;background:#0d1117");
			darkPage.document.body.innerHTML = '<div style="height:600px"></div>';
			darkPage.update();
			darkPage.scrollTo(0, 40);
			var art = new DarkArtStub();
			darkPage.scrollbarArt = art;
			var c = new Reds();
			darkPage.paint(c);
			equals(art.calls > 0 && art.lastDark, true);
			// Fallback (no scrollbarArt) paints light thumb (BAR_DARK) on dark background
			darkPage.scrollbarArt = null;
			var soft = new helder.engine.ui.draw.soft.SoftCanvas();
			soft.begin(200, 100, 0xFF0D1117);
			darkPage.paint(soft);
			var px = haxe.io.Bytes.alloc(200 * 100 * 4);
			soft.readPixels(px);
			var maxLum = 0;
			for (y in 0...100) for (x in 188...200) {
				var o = (y * 200 + x) * 4;
				var r = px.get(o);
				if (r > maxLum) maxLum = r;
			}
			equals(maxLum > 80, true);

			// Light page (#ffffff) on dark-mode OS (page.dark = true)
			var lightPage = new Page(200, 100, null, null, @:privateAccess HtmlOpen.cascade);
			lightPage.dark = true;
			lightPage.document.body.setAttribute("style", "margin:0;background:#ffffff");
			lightPage.document.body.innerHTML = '<div style="height:600px"></div>';
			lightPage.update();
			lightPage.scrollTo(0, 40);
			var lightArt = new DarkArtStub();
			lightPage.scrollbarArt = lightArt;
			lightPage.paint(new Reds());
			equals(lightArt.calls > 0 && !lightArt.lastDark, true);
		});
	});
}

private class DarkArtStub implements helder.engine.ui.scroll.ScrollbarArt {
	public var calls = 0;
	public var lastDark = false;

	public function new() {}

	public function metrics(overlay:Bool):Array<Float>
		return overlay ? [2, 6, 11, 20] : [2, 11, 15, 20];

	public function paint(c:helder.engine.ui.Canvas, vertical:Bool, overlay:Bool, dark:Bool, scale:Float, track:Null<Array<Float>>,
			thumb:Array<Float>, active:Bool, alpha:Float) {
		calls++;
		lastDark = dark;
	}
}

// (where red rectangles are drawn: their tops, translated)
private class Reds implements helder.engine.ui.Canvas {
	public final ys:Array<Float> = [];
	public final thumbs:Array<Float> = [];
	// (red text's tops)
	public final texts:Array<Float> = [];
	var dy = 0.0;

	public function new() {}

	public function translate(dx:Float, dy:Float)
		this.dy += dy;

	public function pushClip(x:Float, y:Float, w:Float, h:Float, radius:Float, ?corners:helder.engine.ui.Corners) {}

	public function popClip() {}

	public function pushOpacity(alpha:Float) {}

	public function pushGroup(alpha:Float, x:Float, y:Float, w:Float, h:Float) {}

	public function popOpacity() {}

	public function pushTransform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {}

	public function popTransform() {}

	public function rect(x:Float, y:Float, w:Float, h:Float, radius:Float, fill:helder.core.Color, borderWidth:Float, border:helder.core.Color,
			?corners:helder.engine.ui.Corners, ?sides:helder.core.geom.Edges, style:helder.engine.ui.BorderStyle = Solid)
		if (fill == 0xFFFF0000) ys.push(y + dy) else if (fill == 0x59000000) thumbs.push(y + dy);

	public function shadow(x:Float, y:Float, w:Float, h:Float, radius:Float, color:helder.core.Color, blur:Float, ?corners:helder.engine.ui.Corners,
		?offset:Array<Float>) {}

	public function insetShadow(x:Float, y:Float, w:Float, h:Float, radius:Float, color:helder.core.Color, blur:Float, dx:Float, dy:Float, spread:Float,
		?corners:helder.engine.ui.Corners) {}

	public function path(p:helder.engine.ui.Path, fill:Null<helder.engine.ui.Paint>, ?stroke:helder.engine.ui.Stroke) {}

	public function image(img:helder.web.image.Image, x:Float, y:Float, w:Float, h:Float, u0:Float, v0:Float, u1:Float, v1:Float, radius:Float,
		?corners:helder.engine.ui.Corners) {}

	public function text(p:helder.engine.ui.Paragraph, x:Float, y:Float, width:Float, align:helder.engine.ui.TextAlign, color:helder.core.Color,
		?colors:Array<helder.core.Color>)
		if (color == 0xFFFF0000) texts.push(y + dy);

	public function textShadow(p:helder.engine.ui.Paragraph, x:Float, y:Float, width:Float, align:helder.engine.ui.TextAlign, color:helder.core.Color, blur:Float,
		?colors:Array<helder.core.Color>) {}
}

private class WheelStub extends helder.engine.ui.box.ReplacedContent {
	public var take:Bool;
	public var calls = 0;
	public var lastX = 0.0;
	public var lastY = 0.0;
	public var lastDx = 0.0;
	public var lastDy = 0.0;

	public function new(take:Bool)
		this.take = take;

	public function paint(p:helder.engine.canvas.Painter, x:Float, y:Float, w:Float, h:Float) {}

	override public function wheel(x:Float, y:Float, dx:Float, dy:Float, eased:Bool, mods:Int, phase:Int, momentum:Int):Bool {
		calls++;
		lastX = x;
		lastY = y;
		lastDx = dx;
		lastDy = dy;
		return take;
	}
}

private class NoEditing implements PageEditing {
	public function new() {}

	public function selectedText(_):String
		return "";

	public function host(_)
		return null;

	public function insert(_, _, _, _) {}

	public function cut(_) {}
}
