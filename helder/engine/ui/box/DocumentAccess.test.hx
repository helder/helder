package helder.engine.ui.box;

import helder.engine.dom.Dom;
import helder.tools.test.Test;
import helder.engine.ui.Page;
import helder.engine.ui.access.AccessTree;
import helder.engine.ui.access.HtmlAccess;
import helder.engine.ui.access.Role;

// A window's HTML document in its accessibility tree: HTML's semantics and
// ARIA's as the tree's nodes, names from accname, actions as DOM events
function tests() {
	function mount(html:String):{ui:Page, doc:helder.engine.dom.Document} {
		var doc = Dom.parse("<!doctype html>" + html);
		var ui = Page.html(300, 200, doc);
		ui.update();
		return {ui: ui, doc: doc};
	}
	function find(t:AccessTree, role:Role):Array<helder.engine.ui.access.AccessNode>
		return [for (id in t.order) if (t.nodes.get(id).role == role) t.nodes.get(id)];
	test("roles and names from HTML and ARIA", () -> {
		var m = mount('<nav aria-label="Main"><a href="/a">Home</a></nav><h2>Title</h2><button>Save</button><div role="checkbox" aria-checked="true" tabindex="0">Done</div><p>Some text</p><input id=q aria-label="Search">');
		var t = m.ui.accessTree();
		equals([for (n in find(t, Navigation)) n.name], ["Main"]);
		equals([for (n in find(t, Link)) n.name], ["Home"]);
		equals([for (n in find(t, Heading)) '${n.name} ${n.level}'], ["Title 2"]);
		equals([for (n in find(t, Button)) n.name], ["Save"]);
		equals([for (n in find(t, CheckBox)) '${n.name} ${n.checked}'], ["Done true"]);
		equals([for (n in find(t, Label)) n.name], ["Some text"]);
		equals([for (n in find(t, TextInput)) n.name], ["Search"]);
	});
	test("a presentational table, a header in main, a stray summary: no roles of their own", () -> {
		var t = mount('<main><header>Top</header><table role=none><tr><td>Cell</td></tr></table><summary>Stray</summary></main><details><summary>More</summary></details>').ui.accessTree();
		equals(find(t, Banner).length + find(t, Row).length + find(t, Cell).length, 0);
		equals([for (n in find(t, Button)) n.name], ["More"]);
	});
	test("names through shadow trees, from a label given to any element, a picture's figcaption", () -> {
		var doc = Dom.parse('<!doctype html><button id=b><span id=host>slotted</span></button><code id=c aria-label="Name">x</code><figure id=f><img id=i src=x><figcaption>Caption</figcaption></figure>');
		doc.getElementById("host").attachShadow({mode: "open"}).innerHTML = "in <slot></slot>";
		var access = new HtmlAccess();
		equals([for (id in ["b", "c", "f", "i"]) access.name(doc.getElementById(id))], ["in slotted", "Name", "", "Caption"]);
	});
	test("a click asked for: the element's click event", () -> {
		var m = mount('<button id=b>Go</button>');
		var clicks = 0;
		m.doc.getElementById("b").addEventListener("click", e -> clicks++);
		var t = m.ui.accessTree();
		var b = find(t, Button)[0];
		assert(m.ui.accessAction(b.id, Click));
		equals(clicks, 1);
	});
}
