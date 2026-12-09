package helder.engine.ui.box;

import helder.engine.css.CssCascade;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.ShadowRoot.StyleSheetData;
import helder.tools.test.Test;

using StringTools;

// Shadow DOM flat-tree BoxTree generation, slots, fallback content, nested
// slots, live DocumentView updates, hit-testing, and UA Shadow Roots.
function tests() {
	describe("Shadow DOM BoxTree & DocumentView", () -> {
		test("shadow root replaces light children; unslotted light children produce no boxes", () -> {
			var doc = Dom.parse('<!doctype html><div id=host><p>hidden-light</p></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<span>shadow-only</span>';
			var t = buildDoc(doc);
			equals(allText(t.root), "shadow-only");
		});

		test("named slots reorder light children and render transparently (display: contents)", () -> {
			var doc = Dom.parse('<!doctype html><div id=host><span slot=b>second</span><span>default</span><span slot=a>first</span></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<slot name=a></slot>|<slot></slot>|<slot name=b></slot>';
			var t = buildDoc(doc);
			equals(allText(t.root), "first|default|second");
		});

		test("slot fallback renders when unassigned and disappears when assigned", () -> {
			var doc = Dom.parse('<!doctype html><div id=host></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<slot>fallback</slot>';
			equals(allText(buildDoc(doc).root), "fallback");

			var p = doc.createElement("span");
			p.appendChild(doc.createTextNode("slotted"));
			host.appendChild(p);
			equals(allText(buildDoc(doc).root), "slotted");
		});

		test("nested slots flatten through multiple shadow roots", () -> {
			var doc = Dom.parse('<!doctype html><div id=outer><span slot=x>deep</span></div>');
			var outer:Element = cast doc.getElementById("outer");
			var sr1 = outer.attachShadow({mode: "open"});
			sr1.innerHTML = '<div id=inner><slot name=x></slot></div>';
			var inner:Element = cast sr1.getElementById("inner");
			var sr2 = inner.attachShadow({mode: "open"});
			sr2.innerHTML = '[<slot></slot>]';
			equals(allText(buildDoc(doc).root), "[deep]");
		});

		test("slotted element inside shadow flex container becomes a flex item", () -> {
			var doc = Dom.parse('<!doctype html><div id=host><span id=item>X</span></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<div style="display:flex"><slot></slot></div>';
			var styles = CssCascade.styles(doc);
			var item:Element = cast doc.getElementById("item");
			// inline span blockified to block because its flat-tree parent past slot (display:contents) is flex
			equals(styles.computed(item).text("display"), "block");
		});

		test("live DocumentView updates on host inheritance, slot reassignment, shadow <style>, and adoptedStyleSheets", () -> {
			var doc = Dom.parse('<!doctype html><style>body { margin: 0; font: 10px/1 Ahem } #host { color: #ff0000 } #host.alt { color: #00ff00 }</style><div id=host><span id=s slot=a>A</span></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<p id=p style="margin:0">P</p><slot name=a></slot><slot name=b>FB</slot>';
			var v = DocumentView.html(doc, {fonts: ahem()});
			v.layout(200, 100);
			v.watch();

			var p:Element = cast sr.getElementById("p");
			var s:Element = cast doc.getElementById("s");
			equals(v.boxesOf(p)[0].style.text.colour, 0xFFFF0000);
			equals(v.boxesOf(s)[0].style.text.colour, 0xFFFF0000);

			// inherited color change on host propagates across shadow root AND through <slot>
			host.setAttribute("class", "alt");
			assert(v.update() >= DocumentView.PAINT);
			equals(v.boxesOf(p)[0].style.text.colour, 0xFF00FF00);
			equals(v.boxesOf(s)[0].style.text.colour, 0xFF00FF00);

			// hit test finds shadow text node
			var h = v.hit(5, 5);
			assert(h != null);
			equals(h.node, p.firstChild);

			// dynamic slot reassignment updates box tree (slot b gets s, fallback disappears)
			s.setAttribute("slot", "b");
			assert(v.update() >= DocumentView.LAYOUT);
			equals(allText(v.tree.root), "PA");

			// adoptedStyleSheets: the host and what it holds styled again
			var sheet = new StyleSheetData();
			sheet.replace('p { color: #0000ff; }');
			sr.adoptedStyleSheets = [sheet];
			equals(v.update(), DocumentView.LAYOUT);
			v.layout(200, 100);
			equals(v.boxesOf(p)[0].style.text.colour, 0xFF0000FF);
		});

		test("hosts inserted with their shadow trees, under a parent restyled with them, are styled as a fresh document is", () -> {
			for (first in [true, false]) {
				var doc = Dom.parse('<!doctype html><style>body { margin: 0; font: 10px/1 Ahem } #list { color: #111 } #list.on { color: #eee }</style><div id=list><div>a</div></div>');
				var v = DocumentView.html(doc, {fonts: ahem()});
				v.layout(200, 100);
				v.watch();
				var list:Element = cast doc.getElementById("list"), items = [], bs = [];
				if (first) list.className = "on";
				for (k in 0...3) {
					var item = doc.createElement("div");
					var sr = item.attachShadow({mode: "open"});
					sr.innerHTML = '<style>.done b { color: #0f0 } i { color: #00f }</style><p class=' + (k == 1 ? 'done' : 'x') + '><b>' + k + '</b><i><slot></slot></i></p>';
					item.append(doc.createTextNode("s" + k));
					list.append(item);
					items.push(item);
					bs.push(sr.lastChild.firstChild);
				}
				if (!first) list.className = "on";
				v.update();
				function colours(k:Int)
					return [for (n in [bs[k].firstChild, items[k].firstChild]) v.boxesOf(n)[0].style.text.colour & 0xFFFFFF];
				equals(colours(0), [0xEEEEEE, 0x0000FF]);
				equals(colours(1), [0x00FF00, 0x0000FF]);
			}
		});

		test("UA Shadow Root renders its internal box tree", () -> {
			var doc = Dom.parse('<!doctype html><div id=ctrl>ignored</div>');
			var ctrl:Element = cast doc.getElementById("ctrl");
			var ua = ctrl.attachUserAgentShadow();
			ua.innerHTML = '<span>ua-content</span>';
			equals(allText(buildDoc(doc).root), "ua-content");
		});
	});
}

private function buildDoc(doc:helder.engine.dom.Document):BoxTree
	return BoxTree.build(doc, CssCascade.styles(doc), {contexts: helder.engine.ui.flow.Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s)});

private function allText(b:Box):String {
	var out = new StringBuf();
	function walk(x:Box) {
		if (x.kind == Text && x.text != null) out.add(x.text);
		for (c in x.children()) walk(c);
	}
	walk(b);
	return out.toString();
}

private function ahem():FontMatch {
	var f = new FontMatch();
	f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
	return f;
}
