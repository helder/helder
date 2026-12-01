package helder.ui;

import helder.test.Test;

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
			var names = [for (id in t.order) if (t.nodes.get(id).role == helder.ui.access.Role.Button) t.nodes.get(id).name];
			equals([Std.string(clicks), Std.string(page.focused == b), Std.string(page.scrollY), names.join(",")], ["1", "true", "120", "Go"]);
		});

		test("closed-world lists: discs by depth, an ol's numbers from its start", () -> {
			// (what a list's tag in markup links)
			ListCounters.use();
			var page = new Page(300, 300, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			function el(tag:String, ?kids:Array<helder.dom.Element>) {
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
			function walk(b:Null<helder.ui.box.Box>) {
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
			final m = helder.css.CssModule.load("helder/css/test-modules/list.module.css");
			var page = new Page(300, 300);
			var doc = page.document;
			function el(c:String, ?kids:Array<helder.dom.Element>) {
				var e = doc.createElement("div");
				e.className = c;
				if (kids != null) for (k in kids) e.append(k);
				return e;
			}
			var item = el(m.item), loose = el(m.item), icon = el(m.icon), row = el(m.row, [icon]);
			doc.body.append(el(m.list, [el(m.box, [item])]), loose, row);
			page.update();
			function size(e:helder.dom.Element) {
				var v = page.view, id = v.fragmentOf(v.boxesOf(e)[0]);
				return v.fragments.height(id) + "x" + v.fragments.width(id);
			}
			var before = [size(item).split("x")[0], size(loose).split("x")[0], size(icon)];
			row.setState(helder.dom.ElementState.HOVER, true);
			page.update();
			equals(before.concat([size(icon)]), ["30", "0", "10x10", "10x50"]);
		});

		test("a closed world's table: its cells side by side in a row, no cascade", () -> {
			// (what a table's tag in markup links)
			helder.ui.flow.TableFlow.use();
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
			function at(e:helder.dom.Element) {
				var id = v.fragmentOf(v.boxesOf(e)[0]), p = v.fragments.absolute(id);
				return [p.x, p.y];
			}
			var pa = at(a), pb = at(b);
			equals([pb[0] > pa[0] + 20 ? 1 : 0, pb[1] == pa[1] ? 1 : 0, Std.isOfType(v.styles, CompiledStyles) ? 1 : 0], [1, 1, 1]);
		});

		test("a closed world's dialog and popover: no box until open, then one", () -> {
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
			p.setState(helder.dom.ElementState.POPOVER_OPEN, true);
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
			var input:helder.dom.HTMLInputElement = cast helder.ui.controls.TextControl.attach(doc.createElement("input"));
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
			page.keyDown("a".code, helder.os.Mods.META);
			page.keyDown("x".code, helder.os.Mods.META);
			var cut = [input.value, clip.text];
			page.keyDown("v".code, helder.os.Mods.META);
			page.keyDown("v".code, helder.os.Mods.META);
			equals([typed, cut[0], cut[1], input.value, Std.string(inputs)], ["hXi", "", "hXi", "hXihXi", "5"]);
		});

		test("a checkbox toggled by Space, a radio's group checked one at a time, their change events", () -> {
			var page = new Page(300, 100, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			function input(type:String, ?name:String):helder.dom.HTMLInputElement {
				var e = doc.createElement("input");
				e.setAttribute("type", type);
				if (name != null) e.setAttribute("name", name);
				return cast helder.ui.controls.TextControl.attach(e);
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
			var sel:helder.dom.HTMLSelectElement = cast helder.ui.controls.SelectControl.attach(doc.createElement("select"));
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
			var popup = helder.ui.controls.SelectControl.of(sel).popup;
			var rows = popup == null ? 0 : popup.childNodes.length;
			page.keyDown(Key.DOWN, 0);
			page.keyDown(Key.ENTER, 0);
			equals([Std.string(rows), sel.value, Std.string(changes), Std.string(helder.ui.controls.SelectControl.of(sel).popup == null)], ["3", "two", "1", "true"]);
		});

		test("details: its content hidden until open, a summary's click opening it, its marker turned", () -> {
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
				function walk(b:Null<helder.ui.box.Box>) {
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
			function check(id:Null<String>):helder.dom.HTMLInputElement {
				var e = doc.createElement("input");
				e.setAttribute("type", "checkbox");
				if (id != null) e.id = id;
				return cast helder.ui.controls.TextControl.attach(e);
			}
			var a = check("a"), b = check(null);
			var la = doc.createElement("label"), lb = doc.createElement("label");
			la.setAttribute("for", "a");
			la.textContent = "A";
			lb.append(b, doc.createTextNode("B"));
			doc.body.append(a, la, lb);
			page.update();
			@:privateAccess page.activated(la);
			@:privateAccess page.activated(lb);
			equals([a.checked, b.checked], [true, true]);
		});

		test("a module's list-style none, overflow-x and vertical-align held without the cascade", () -> {
			final m = helder.css.CssModule.load("helder/css/test-modules/more.module.css");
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
			function walk(b:Null<helder.ui.box.Box>) {
				while (b != null) {
					if (b.markerPseudo()) marks++;
					walk(b.first);
					b = b.next;
				}
			}
			walk(page.view.tree.root);
			var s = page.view.styles.style(box);
			equals([Std.string(marks), s.overflowX, s.overflowY, StringTools.hex(page.view.styles.style(li).text.colour)], ["0", "scroll", "hidden", "FFFF0000"]);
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

		test("a scrollbar's thumb dragged: the viewport scrolled as far as it moved", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var tall = page.document.createElement("div");
			tall.setAttribute("style", "height:400px");
			page.document.body.setAttribute("style", "margin:0");
			page.document.body.append(tall);
			page.update();
			page.pointerDown(196, 5, 1);
			page.pointerMove(196, 30);
			page.pointerUp(196, 30, 1);
			// (a thumb of 25 points: 75 of travel for 300 of scroll)
			equals(page.scrollY, 100);
		});

		test("a trackpad past the top: stretched with resistance, sprung back at the gesture's end", () -> {
			HtmlRenderer.styleValue(null);
			var page = new Page(200, 100);
			var tall = page.document.createElement("div");
			tall.setAttribute("style", "height:500px");
			page.document.body.append(tall);
			page.update();
			page.wheel(50, 50, 0, -50, false, -1, helder.os.ScrollPhase.Began);
			var pulled = page.scrollY;
			page.wheel(50, 50, 0, 0, false, -1, helder.os.ScrollPhase.Ended);
			Clock.tick(1);
			Clock.tick(2);
			equals([pulled < 0 && pulled > -50 ? 1 : 0, page.scrollY], [1, 0]);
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
			// (its thumb: none until it moves, then 60 of 360 seen, 24 at least, 30 of 300 down)
			equals([thumb, c.thumbs.join(",")], ["", "5.6"]);
		});
	});
}

// (where red rectangles are drawn: their tops, translated)
private class Reds implements helder.ui.Canvas {
	public final ys:Array<Float> = [];
	public final thumbs:Array<Float> = [];
	var dy = 0.0;

	public function new() {}

	public function translate(dx:Float, dy:Float)
		this.dy += dy;

	public function pushClip(x:Float, y:Float, w:Float, h:Float, radius:Float, ?corners:helder.ui.Corners) {}

	public function popClip() {}

	public function pushOpacity(alpha:Float) {}

	public function pushGroup(alpha:Float, x:Float, y:Float, w:Float, h:Float) {}

	public function popOpacity() {}

	public function pushTransform(a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {}

	public function popTransform() {}

	public function rect(x:Float, y:Float, w:Float, h:Float, radius:Float, fill:helder.gfx.Color, borderWidth:Float, border:helder.gfx.Color,
			?corners:helder.ui.Corners, ?sides:helder.os.Edges, style:helder.ui.BorderStyle = Solid)
		if (fill == 0xFFFF0000) ys.push(y + dy) else if (fill == 0x66000000) thumbs.push(y + dy);

	public function shadow(x:Float, y:Float, w:Float, h:Float, radius:Float, color:helder.gfx.Color, blur:Float, ?corners:helder.ui.Corners,
		?offset:Array<Float>) {}

	public function insetShadow(x:Float, y:Float, w:Float, h:Float, radius:Float, color:helder.gfx.Color, blur:Float, dx:Float, dy:Float, spread:Float,
		?corners:helder.ui.Corners) {}

	public function path(p:helder.ui.Path, fill:Null<helder.ui.Paint>, ?stroke:helder.ui.Stroke) {}

	public function image(img:helder.image.Image, x:Float, y:Float, w:Float, h:Float, u0:Float, v0:Float, u1:Float, v1:Float, radius:Float,
		?corners:helder.ui.Corners) {}

	public function text(p:helder.ui.Paragraph, x:Float, y:Float, width:Float, align:helder.ui.TextAlign, color:helder.gfx.Color,
		?colors:Array<helder.gfx.Color>) {}

	public function textShadow(p:helder.ui.Paragraph, x:Float, y:Float, width:Float, align:helder.ui.TextAlign, color:helder.gfx.Color, blur:Float,
		?colors:Array<helder.gfx.Color>) {}
}
