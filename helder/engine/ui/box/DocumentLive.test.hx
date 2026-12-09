package helder.engine.ui.box;

import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.Text;
import helder.tools.test.Test;

// A live document (DocumentView.watch, update): what each change redoes by
// its properties' impact (a colour repainted, a width laid out again, a
// display the box tree made again, a text changed in place, children
// inserted the tree made again).
function tests() {
	describe("DocumentView live", () -> {
		test("a theme's token changed repaints its readers alone; a scheme flipped restyles what its query matches", () -> {
			var v = DocumentView.html(Dom.parse('<!doctype html><style>#a { color: var(--fg) } @media (prefers-color-scheme: dark) { #b { color: #fff } }</style><p id=a>a</p><p id=b>b</p><p id=c>c</p>'),
				{fonts: ahem(), theme: ["fg" => helder.core.css.Css.values("#ff0000")]});
			v.layout(300, 200);
			v.watch();
			var c = v.boxesOf(el(v, "c"))[0].style;
			equals(v.boxesOf(el(v, "a"))[0].style.text.colour, 0xFFFF0000);
			equals(v.retheme(["fg" => helder.core.css.Css.values("#0000ff")]), DocumentView.PAINT);
			equals(v.boxesOf(el(v, "a"))[0].style.text.colour, 0xFF0000FF);
			equals(v.boxesOf(el(v, "c"))[0].style == c, true);
			equals(v.retheme(["fg" => helder.core.css.Css.values("#0000ff")], "dark") >= DocumentView.PAINT, true);
			equals(v.boxesOf(el(v, "b"))[0].style.text.colour, 0xFFFFFFFF);
			equals(v.boxesOf(el(v, "c"))[0].style == c, true);
		});
		test("a hover's colour repaints", () -> {
			var v = live('<style>a:hover { color: #f00 } a { color: #00f }</style><a id=a href=x>link</a> after');
			var a = el(v, "a");
			a.setState(ElementState.HOVER, true);
			equals(v.update(), DocumentView.PAINT);
			equals(v.boxesOf(a)[0].style.text.colour, 0xFFFF0000);
			// (its text's run: the element's style)
			equals(v.boxesOf(a.firstChild)[0].style.text.colour, 0xFFFF0000);
			a.setState(ElementState.HOVER, false);
			equals(v.update(), DocumentView.PAINT);
			equals(v.boxesOf(a.firstChild)[0].style.text.colour, 0xFF0000FF);
			equals(v.update(), DocumentView.NOTHING);
		});
		test("an inherited colour reaches the children", () -> {
			var v = live('<style>div:hover { color: #0f0 }</style><div id=d><p id=p>x</p></div>');
			el(v, "d").setState(ElementState.HOVER, true);
			equals(v.update(), DocumentView.PAINT);
			equals(v.boxesOf(el(v, "p"))[0].style.text.colour, 0xFF00FF00);
		});
		test("a custom property reaches what changed with it, whichever changed first", () -> {
			for (first in [true, false]) {
				var v = live('<style>#t { --a: #111; --b: #222 } #t.d { --a: #eee; --b: #ddd } p { color: var(--b) } p.on { color: var(--a) }</style>' +
					'<div id=t><div><div><p id=p class=on>x</p><p id=q>y</p><p id=r>z</p></div></div></div>');
				var t = el(v, "t"), p = el(v, "p"), q = el(v, "q");
				function colours()
					return [for (id in ["p", "q", "r"]) v.boxesOf(el(v, id).firstChild)[0].style.text.colour & 0xFFFFFF];
				equals(colours(), [0x111111, 0x222222, 0x222222]);
				for (dark in [true, false, true]) {
					if (first) t.className = dark ? "d" : "";
					p.className = dark ? "" : "on";
					q.className = dark ? "on" : "";
					if (!first) t.className = dark ? "d" : "";
					v.update();
					equals(colours(), dark ? [0xDDDDDD, 0xEEEEEE, 0xDDDDDD] : [0x111111, 0x222222, 0x222222]);
				}
			}
		});
		test("the text of display: contents, a button's too (its shadow tree's slot), follows a hover's colour", () -> {
			var page = new helder.engine.ui.Page(300, 200, Dom.parse('<!doctype html><style>.b { color: #111; font: 10px Ahem } .b:hover { color: #eee } .b.w:hover { font-size: 20px }</style>' +
				'<button class=b id=a>a</button><div class=b id=b><span style="display: contents">b</span></div><div class=b id=c style="display: contents">c</div>'), {fonts: ahem()});
			page.update();
			var v = page.view;
			function text(id:String) {
				var e = el(v, id), t = e.firstChild;
				return v.boxesOf(t.firstChild ?? t)[0].style.text;
			}
			for (id in ["a", "b", "c"]) for (on in [true, false, true]) {
				el(v, id).setState(ElementState.HOVER, on);
				page.update();
				equals(id + (text(id).colour & 0xFFFFFF), id + (on ? 0xEEEEEE : 0x111111));
			}
			el(v, "a").className = "b w";
			page.update();
			equals(text("a").size, 20.0);
		});
		test("a style attribute patched under a parent's new colour has it", () -> {
			var v = live('<div id=d style="color: #111"><p id=p style="opacity: 0.5">x</p></div>');
			el(v, "p").setAttribute("style", "opacity: 0.6");
			el(v, "d").setAttribute("style", "color: #eee");
			v.update();
			equals(v.boxesOf(el(v, "p").firstChild)[0].style.text.colour & 0xFFFFFF, 0xEEEEEE);
		});
		test("a colour reaches the children where the tree is made again with it", () -> {
			var v = live('<style>#t { --a: #111 } #t.d { --a: #eee } p { color: var(--a) }</style><div id=t><div><p id=p>x</p></div></div>');
			el(v, "t").className = "d";
			v.document.documentElement.setAttribute("style", "display: flex");
			v.document.documentElement.appendChild(v.document.createElement("div"));
			equals(v.update(), DocumentView.TREE);
			equals(v.boxesOf(el(v, "p").firstChild)[0].style.text.colour & 0xFFFFFF, 0xEEEEEE);
		});
		test("a width lays out again as a fresh layout does", () -> {
			var html = '<style>body { margin: 0; font: 10px/1 Ahem } .w { width: 50px } #b:hover { width: 120px }</style><div id=a class=w>aa aa</div><div id=b class=w>bb bb bb</div><p>after</p>';
			var v = live(html);
			el(v, "b").setState(ElementState.HOVER, true);
			equals(v.update(), DocumentView.LAYOUT);
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + html.split("#b:hover").join("#b")), {fonts: ahem()});
			fresh.layout(300, 200);
			equals(geometry(v), geometry(fresh));
		});
		test("a display remakes its boxes alone", () -> {
			var v = live('<style>#a:hover { display: none }</style><div id=a>x</div><div id=b>y</div>');
			var b = v.boxesOf(el(v, "b"))[0];
			el(v, "a").setState(ElementState.HOVER, true);
			equals(v.update(), DocumentView.LAYOUT);
			equals(v.boxesOf(el(v, "b"))[0] == b, true);
			equals(v.boxesOf(el(v, "a")).length, 0);
		});
		test("a text changed in place", () -> {
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem }</style><div id=a style="width:40px">ab</div><div id=b>z</div>');
			var t:Text = cast el(v, "a").firstChild;
			t.data = "ab cd ef";
			equals(v.update(), DocumentView.LAYOUT);
			equals(top(v, "b"), 30.0);
		});
		test("a title's text replaced keeps the boxes", () -> {
			var v = live('<title id=t>a</title><p id=p>p</p>');
			var p = v.boxesOf(el(v, "p"))[0];
			el(v, "t").textContent = "b";
			equals(v.update() < DocumentView.TREE, true);
			equals(v.boxesOf(el(v, "p"))[0] == p, true);
		});
		test("a removed list's items let go of their boxes", () -> {
			var v = live('<ul id=u><li id=a>a</li></ul>');
			var a = el(v, "a");
			equals(v.boxesOf(a).length > 0, true);
			var li = v.document.createElement("li");
			el(v, "u").replaceChildren(li);
			li.remove();
			v.update();
			equals(v.boxesOf(a).length, 0);
			equals(v.boxesOf(li).length, 0);
		});
		test("children inserted where they can't be spliced remake their parent's block, the rest kept", () -> {
			var v = live('<ul id=u><li>a</li></ul><p id=p>p</p>');
			var u = el(v, "u"), p = v.boxesOf(el(v, "p"))[0];
			var li = v.document.createElement("li");
			li.append(v.document.createTextNode("b"));
			u.append(li);
			equals(v.update(), DocumentView.LAYOUT);
			equals(v.boxesOf(li).length > 0, true);
			equals(v.boxesOf(el(v, "p"))[0] == p, true);
		});
		test("children inserted under a parent restyled with them inherit its new style", () -> {
			for (first in [true, false]) {
				var v = live('<style>#d { color: #111 } #d.on { color: #eee } #d.on b { color: #0f0 }</style><div id=d><p>a</p></div>');
				var d = el(v, "d"), p = v.document.createElement("p"), s = v.document.createElement("span"), b = v.document.createElement("b");
				s.append(v.document.createTextNode("x"));
				b.append(v.document.createTextNode("y"));
				p.append(s, b);
				if (first) d.className = "on";
				d.append(p);
				if (!first) d.className = "on";
				v.update();
				equals(v.boxesOf(s.firstChild)[0].style.text.colour & 0xFFFFFF, 0xEEEEEE);
				equals(v.boxesOf(b.firstChild)[0].style.text.colour & 0xFFFFFF, 0x00FF00);
			}
		});
		test("children inserted restyle the siblings they change, and are styled as a fresh document is", () -> {
			var v = live('<style>li { color: #111 } li:last-child { color: #eee } li + li > i { color: #0f0 }</style><ul id=u><li id=a>a</li></ul>');
			var li = v.document.createElement("li"), i = v.document.createElement("i");
			i.append(v.document.createTextNode("b"));
			li.append(i);
			el(v, "u").append(li);
			v.update();
			equals(v.boxesOf(el(v, "a").firstChild)[0].style.text.colour & 0xFFFFFF, 0x111111);
			equals(v.boxesOf(i.firstChild)[0].style.text.colour & 0xFFFFFF, 0x00FF00);
			var fresh = live('<style>li { color: #111 } li:last-child { color: #eee } li + li > i { color: #0f0 }</style><ul id=u><li id=a>a</li><li><i>b</i></li></ul>');
			equals(styles(v), styles(fresh));
		});
		test("a tree made again keeps nothing of the one before: its styles' inline styles made again with it", () -> {
			var v = live('<style>body { font: 10px/1 Ahem }</style><p id=p>a <b id=b>b</b> c</p>');
			// (made again as a change it can't splice makes it, its elements' styles kept)
			var was = v.tree;
			@:privateAccess v.build();
			v.layout(300, 200);
			equals(v.tree == was, false);
			function rootOf(b:Box):Box {
				while (b.parent != null) b = b.parent;
				return b;
			}
			// (each style's inline style kept is of a box of this tree, not one of the tree made before, which it kept whole)
			var styles = [for (id in ["p", "b"]) for (b in v.boxesOf(el(v, id))) for (k in [b, b.first]) if (k != null) k.style];
			var kept = [for (s in styles) for (i in @:privateAccess s.inlines) if (i != null) rootOf(i.box) == v.tree.root];
			assert(kept.length > 0);
			equals(kept.indexOf(false), -1);
		});
		test("a viewport unit at another width restyles, the boxes kept", () -> {
			var v = live('<style>body { margin: 0 } #a { width: 50vw; height: 10px }</style><div id=a></div><div id=b>y</div>');
			var a = v.boxesOf(el(v, "a"))[0];
			v.layout(400, 200);
			equals(v.boxesOf(el(v, "a"))[0] == a, true);
			equals(v.fragments.width(v.fragmentOf(a)), 200.0);
		});
		test("a media query that changes restyles what it matches", () -> {
			var v = live('<style>@media (max-width: 250px) { #a { color: #f00 } }</style><p id=a>x</p><p id=b>y</p>');
			var b = v.boxesOf(el(v, "b"))[0];
			v.layout(200, 200);
			equals(v.boxesOf(el(v, "b"))[0] == b, true);
			equals(v.boxesOf(el(v, "a"))[0].style.text.colour, 0xFFFF0000);
		});
		test("a display a query changes remakes its block alone", () -> {
			var html = '<style>body { margin: 0; font: 10px/1 Ahem } @media (max-width: 250px) { span { display: block } }</style><div id=a>w <span>x</span> y</div><div id=b>z</div>';
			var v = live(html);
			var b = v.boxesOf(el(v, "b"))[0];
			v.layout(200, 200);
			equals(v.boxesOf(el(v, "b"))[0] == b, true);
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			fresh.layout(200, 200);
			equals(geometry(v), geometry(fresh));
		});
		test("a block after floats laid out again as a fresh layout does", () -> {
			var html = '<style>body { margin: 0; font: 10px/1 Ahem } .f { float: left; width: 50px; height: 25px }</style><div class=f></div><p>aa aa aa aa</p><p>bb bb bb bb bb</p>';
			var v = live(html);
			v.layout(100, 200);
			v.layout(300, 200);
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			fresh.layout(300, 200);
			equals(geometry(v), geometry(fresh));
		});
		test("a paint order made from the last one's contexts is the one made afresh", () -> {
			var rows = [for (i in 0...40) '<div class=r style="z-index: ${i % 3}"><span id=t$i>row $i</span><b style="opacity: 0.5">x</b></div>'].join("");
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem } .r { position: relative; display: flex; gap: 4px }</style>' + rows);
			v.order;
			// (three layouts: the third's order the first's made again, PaintOrder.again)
			for (t in ["row seven, longer", "seven", "row seven, longer still"]) {
				(cast el(v, "t7").firstChild : Text).data = t;
				equals(v.update(), DocumentView.LAYOUT);
				var made = v.order, fresh = new PaintOrder(v.fragments, v.root);
				equals(made.count, fresh.count);
				equals([for (k in 0...made.count) '${made.steps[k]} ${made.fragments[k]} ${made.xs[k]},${made.ys[k]} ${made.kinds[made.stateOf[k]]}'].join("\n"),
					[for (k in 0...fresh.count) '${fresh.steps[k]} ${fresh.fragments[k]} ${fresh.xs[k]},${fresh.ys[k]} ${fresh.kinds[fresh.stateOf[k]]}'].join("\n"));
				equals(made.parents.length, fresh.parents.length);
				equals(made.reused > 30, true);
			}
		});
		test("a paint copies what it recorded of unchanged contexts: the calls painting them makes", () -> {
			var rows = [for (i in 0...40) '<div class=r><span id=t$i>row $i</span></div>'].join("");
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem } .r { position: relative; background: #eee; border: 1px solid #999 }</style>' + rows);
			var list = new helder.engine.ui.draw.DisplayList(), painter = new UiPainter(null, 0, 0);
			function record(l:helder.engine.ui.draw.DisplayList) {
				l.begin();
				painter.begin(l, 300, 200, 1, 0, 0, 300, 200);
				v.paint(painter, [0, 0, 300, 200]);
				painter.end();
			}
			record(list);
			(cast el(v, "t3").firstChild : Text).data = "row three";
			equals(v.update(), DocumentView.LAYOUT);
			v.order;
			record(list);
			var copied = @:privateAccess v.spans.copied;
			PaintSpans.off = true;
			var whole = new helder.engine.ui.draw.DisplayList();
			record(whole);
			PaintSpans.off = false;
			// (the rows seen but the one changed copied; the same calls and numbers as the paint of them all)
			equals(copied >= 10, true);
			@:privateAccess {
				equals([list.ni, list.nf], [whole.ni, whole.nf]);
				equals([for (i in 0...list.ni) list.ints[i]], [for (i in 0...whole.ni) whole.ints[i]]);
				equals([for (i in 0...list.nf) list.floats[i]], [for (i in 0...whole.nf) whole.floats[i]]);
			}
			// (a colour restyled, its context the same: nothing copied, the colour painted)
			el(v, "t5").parentElement.setAttribute("style", "background: #f00");
			equals(v.update(), DocumentView.PAINT);
			record(list);
			equals(@:privateAccess v.spans.copied, 0);
			PaintSpans.off = true;
			record(whole);
			PaintSpans.off = false;
			@:privateAccess equals([for (i in 0...list.nf) list.floats[i]], [for (i in 0...whole.nf) whole.floats[i]]);
		});
		test("a paint copies its runs of steps that paint the same, in a context not flat too", () -> {
			// (a layer in it: the root's context not flat, its spans not copied whole)
			var rows = [for (i in 0...60) '<div id=r$i class=r><span id=t$i>row $i</span></div>'].join("") + '<div style="opacity: 0.5">z</div>';
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem } .r { background: #eee; border: 1px solid #999; color: #123 }</style>' + rows);
			var list = new helder.engine.ui.draw.DisplayList(), painter = new UiPainter(null, 0, 0);
			function record(l:helder.engine.ui.draw.DisplayList) {
				l.begin();
				painter.begin(l, 300, 200, 1, 0, 0, 300, 200);
				v.paint(painter, [0, 0, 300, 200]);
				painter.end();
			}
			// (what the paint copied the same calls and numbers as a paint of it all; that one keeps none, the next
			// paint into the list recording what the one after it copies)
			function same() {
				var whole = new helder.engine.ui.draw.DisplayList();
				PaintSpans.off = true;
				record(whole);
				PaintSpans.off = false;
				@:privateAccess {
					equals([list.ni, list.nf], [whole.ni, whole.nf]);
					equals([for (i in 0...list.ni) list.ints[i]], [for (i in 0...whole.ni) whole.ints[i]]);
					equals([for (i in 0...list.nf) list.floats[i]], [for (i in 0...whole.nf) whole.floats[i]]);
				}
				record(list);
			}
			function copied():Int
				return @:privateAccess v.spans.runsCopied;
			record(list);
			record(list);
			equals(copied() > 0, true);
			equals(@:privateAccess v.spans.runsRecorded, 0);
			same();
			// (a row's text laid out again: the runs around it copied)
			(cast el(v, "t3").firstChild : Text).data = "row three";
			equals(v.update(), DocumentView.LAYOUT);
			record(list);
			equals(copied() > 0, true);
			equals(@:privateAccess v.spans.runsRecorded > 0, true);
			same();
			// (a colour restyled: its box's run painted again, in the colour)
			el(v, "r5").setAttribute("style", "background: #f00; color: #0f0");
			equals(v.update(), DocumentView.PAINT);
			record(list);
			equals(copied() > 0, true);
			same();
			// (a decoration restyled: what it paints is other boxes' text, nothing copied)
			v.document.body.setAttribute("style", "text-decoration: underline");
			v.update();
			record(list);
			equals(copied(), 0);
			same();
		});
		test("a window's paint order made from the last one of the same window is the one made afresh", () -> {
			var rows = [for (i in 0...40) '<div class=r style="z-index: ${i % 3}"><span id=t$i>row $i</span></div>'].join("");
			var v = live('<style>body { margin: 0; font: 10px/1 Ahem } .r { position: relative }</style>' + rows);
			var window = [50.0, 150.0], last = new PaintOrder(v.fragments, v.root, null, 0, window);
			var made = new PaintOrder(v.fragments, v.root, null, 0, [50.0, 150.0], last), fresh = new PaintOrder(v.fragments, v.root, null, 0, window);
			equals(made.reused > 0, true);
			equals([for (k in 0...made.count) '${made.steps[k]} ${made.fragments[k]} ${made.xs[k]},${made.ys[k]}'].join("\n"),
				[for (k in 0...fresh.count) '${fresh.steps[k]} ${fresh.fragments[k]} ${fresh.xs[k]},${fresh.ys[k]}'].join("\n"));
			// (another window: nothing of the last one's)
			equals(new PaintOrder(v.fragments, v.root, null, 0, [0.0, 100.0], last).reused, 0);
		});
		slow("a long document laid out to a cut, exactly, then on to its end as a fresh layout", () -> {
			var html = '<style>body { margin: 0; font: 10px/1 Ahem } section { margin: 4px 0 } @media (max-width: 110px) { p { margin: 2px 0 } em { display: block } }</style>'
				+ [for (i in 0...3000) '<section id=s$i><p>a$i bb <em>cc</em></p><p>dd ee ff gg hh</p><p>ii</p><p>jj kk</p><p>ll</p><p>mm nn oo</p><p>pp</p><p>qq rr</p></section>'].join("");
			var v = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			v.upTo(200);
			v.layout(120, 200);
			// (across the query: what is laid out styled again now, what is past the cut when it gets there)
			v.layout(100, 200);
			equals(v.partial, true);
			equals(laid(v) < 400, true);
			var a = v.anchor(50), at = v.laidTo();
			equals(v.extend(30000), true);
			equals(v.laidTo() >= 30000 && v.laidTo() > at, true);
			// (what is above the cut stays where it was)
			equals(v.moved(a), 0.0);
			var far = v.boxesOf(el(v, "s2900"))[0];
			v.show(far);
			equals(v.fragmentOf(far) >= 0, true);
			v.finish();
			equals(v.partial, false);
			v.layout(120, 200);
			v.layout(100, 200);
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			fresh.layout(100, 200);
			equals(geometry(v), geometry(fresh));
		});
		slow("a long document in a block of its own, a flex row's item, laid out to a cut too", () -> {
			var html = '<style>body { margin: 0; font: 10px/1 Ahem; display: flex } #menu { position: fixed; width: 20px } #spec { overflow: hidden; flex-grow: 1; flex-basis: 0 } section { margin: 4px 0 } @media (max-width: 110px) { body { display: block } #spec { line-height: 1.5 } p { margin: 2px 0 } }</style><div id=menu>m</div><div id=spec>'
				+ [for (i in 0...3000) '<section id=s$i><p>a$i bb cc</p><p>dd ee ff gg hh</p><p>ii</p><p>jj kk</p><p>ll</p><p>mm nn oo</p><p>pp</p><p>qq rr</p></section>'].join("") + '</div>';
			var v = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			v.upTo(200);
			v.layout(120, 200);
			equals(v.partial, true);
			equals(laid(v) < 400, true);
			// (across the query: the body a block, the cut in the block of its own; what is past it styled as the tree
			// is made, by what the query's rules match there and what they inherit)
			v.layout(100, 200);
			equals(v.partial, true);
			equals(laid(v) < 400, true);
			v.finish();
			var fresh = DocumentView.html(Dom.parse('<!doctype html>' + html), {fonts: ahem()});
			fresh.layout(100, 200);
			equals(geometry(v), geometry(fresh));
			v.upTo(200);
			v.layout(120, 200);
			equals(v.partial, true);
			v.finish();
			fresh.layout(120, 200);
			equals(geometry(v), geometry(fresh));
		});
		test("detached subtree mutations do not mark document dirty or disable splice", () -> {
			var v = live('<div id=host><div id=a style="height:20px"></div></div>');
			var svg = v.document.createElementNS("http://www.w3.org/2000/svg", "svg");
			svg.setAttribute("viewBox", "0 0 16 16");
			var path = v.document.createElementNS("http://www.w3.org/2000/svg", "path");
			path.setAttribute("d", "M0 0 L10 10");
			svg.appendChild(path);
			// None of these detached mutations should dirty the watched view
			equals(v.update(), DocumentView.NOTHING);
			// Setting non-styled attributes on a detached element must not null out `added` before a connected splice
			var btn = v.document.createElement("button");
			btn.setAttribute("type", "button");
			var box = v.document.createElement("div");
			box.setAttribute("style", "height:30px");
			el(v, "host").appendChild(box);
			equals(v.update(), DocumentView.LAYOUT);
		});
		test("a ::before that comes, goes or changes while its element's style stays", () -> {
			var html = '<style>body { font: 10px/1 Ahem; margin: 0 } .on::before { content: "ab" } .wide::before { content: "abcd" } .tall::before { font-size: 20px }</style><div id=a>x</div><span id=b>y</span>';
			var v = live(html);
			for (c in ["on", "on wide", "wide", "wide tall", "tall", ""]) {
				for (id in ["a", "b"]) el(v, id).className = c;
				v.update();
				v.layout(300, 200);
				equals(geometry(v), fresh(v));
			}
		});
		test("inline blocks put in and taken out of lines keep their siblings' boxes", () -> {
			var v = live('<style>body { font: 10px/1 Ahem; margin: 0 } i { display: inline-block; width: 20px; height: 10px }</style><div id=a><i id=b></i><i id=c></i></div>');
			var a = el(v, "a"), c = v.boxesOf(el(v, "c"))[0], made = v.document.createElement("i");
			a.insertBefore(made, el(v, "c"));
			equals(v.update(), DocumentView.LAYOUT);
			v.layout(300, 200);
			equals(v.boxesOf(el(v, "c"))[0] == c, true);
			equals(v.fragments.x(v.fragmentOf(c)), 40.0);
			el(v, "b").remove();
			equals(v.update(), DocumentView.LAYOUT);
			v.layout(300, 200);
			equals(v.boxesOf(el(v, "c"))[0] == c, true);
			equals(v.fragments.x(v.fragmentOf(c)), 20.0);
		});
		test("changes of inline content lay out as a document made so does", () -> {
			var css = '<style>body { font: 10px/1 Ahem; margin: 0 } i { display: inline-block; padding: 1px } p { margin: 3px } u { float: left; width: 7px; height: 7px } '
				+ 's { display: inline-flex } q::before, q::after { content: "" } .b::before { content: "b" } .b + .c::after { content: "ab" } i.l::first-letter { font-size: 20px } i:empty { width: 5px; height: 5px } .n { display: none }</style>';
			var seed = 7;
			function pick(n:Int):Int {
				seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
				return (seed >> 8) % n;
			}
			var tags = ["i", "i", "i", "i", "i", "b", "p", "u", "s", "q"], classes = ["", "", "b", "c", "l", "n"];
			for (_ in 0...60) {
				var v = live(css + "<div id=a></div>");
				for (_ in 0...25) {
					for (_ in 0...1 + pick(3)) {
						var all = [el(v, "a")], k = 0;
						while (k < all.length) {
							var c = all[k++].firstElementChild;
							while (c != null) {
								all.push(c);
								c = c.nextElementSibling;
							}
						}
						var at = all[pick(3) == 0 ? 0 : pick(all.length)];
						switch pick(6) {
							case 0 if (at.id != "a"): at.remove();
							case 1: at.insertBefore(v.document.createTextNode([" ", "x", "y z"][pick(3)]), at.firstChild);
							case 2 if (at.id != "a"): at.className = classes[pick(classes.length)];
							case _:
								var e = v.document.createElement(tags[pick(tags.length)]);
								e.className = classes[pick(classes.length)];
								at.insertBefore(e, pick(2) == 0 ? at.firstChild : at.lastChild);
						}
					}
					v.update();
					v.layout(300, 200);
					equals(geometry(v), fresh(v));
				}
			}
		});
	});
}

// (the geometry of the document as it is now, laid out from nothing)
private function fresh(v:DocumentView):String {
	var made = DocumentView.html(cast v.document.cloneNode(true), {fonts: ahem()});
	made.layout(300, 200);
	return geometry(made);
}

private function live(body:String):DocumentView {
	var v = DocumentView.html(Dom.parse('<!doctype html>' + body), {fonts: ahem()});
	v.layout(300, 200);
	v.watch();
	return v;
}

private function el(v:DocumentView, id:String):Element
	return v.document.getElementById(id);

// (every box's node and colour, in the tree's order)
private function styles(v:DocumentView):String {
	var out = [];
	function walk(b:Box) {
		var n = BoxTree.nodeOf(b);
		out.push((n == null ? "-" : n.nodeName) + " " + StringTools.hex(b.style.text.colour, 8));
		var c = b.first;
		while (c != null) {
			walk(c);
			c = c.next;
		}
	}
	walk(v.tree.root);
	return out.join("\n");
}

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

// (the fragments of its last layout)
private function laid(v:DocumentView):Int {
	var f = v.fragments, n = 0, stack = [v.root];
	while (stack.length > 0) {
		var id = stack.pop();
		n++;
		var c = f.first(id);
		while (c >= 0) {
			stack.push(c);
			c = f.next(c);
		}
	}
	return n;
}

private function top(v:DocumentView, id:String):Float {
	var e = v.document.getElementById(id), f = v.fragments;
	for (k in 0...f.count) if (f.kind(k) == Fragments.BOX && BoxTree.nodeOf(f.box(k)) == e && f.box(k).lines != null) return f.absolute(k).y;
	return Math.NaN;
}

private function ahem():FontMatch {
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	return f;
}
