package helder.engine.dom;

import helder.tools.test.Gen;
import helder.tools.test.Test;

using StringTools;

// helder.engine.dom: the parser's documents and fragments (its conformance is
// tests/dom's, natively), the DOM's algorithms and their errors, the
// serialization, then properties: generated markup parsed, serialized and
// parsed again is the same tree; mutated pages parse without throwing,
// each in bounded time.
function tests() {
	test("createHTMLDocument", () -> {
		var d = new Document().implementation.createHTMLDocument("T");
		equals(Dom.serialize(d), "<!DOCTYPE html><html><head><title>T</title></head><body></body></html>");
		equals(d.body.namespaceURI, "http://www.w3.org/1999/xhtml");
		equals(d.title, "T");
	});
	describe("parse", () -> {
		test("<noscript> is text where scripts run", () -> {
			var html = "<html><head><noscript><style>p{}</style></noscript></head><body><noscript><img src=a></noscript></body></html>";
			var doc = Dom.parse(html, null, true, true);
			equals(doc.getElementsByTagName("style").length + doc.getElementsByTagName("img").length, 0);
			equals(Dom.serialize(doc), html);
			doc.body.innerHTML = "<noscript><b>x</b></noscript>";
			equals(doc.getElementsByTagName("b").length, 0);
			equals(doc.body.innerHTML, "<noscript><b>x</b></noscript>");
			equals(Dom.parse(html).getElementsByTagName("img").length, 1);
		});
		test("a document", () -> {
			var doc = Dom.parse("<!doctype html><title> A  &amp;\nB </title><p class=x>Hi");
			equals(doc.mode, NoQuirks);
			equals(doc.compatMode, "CSS1Compat");
			equals(doc.doctype.name, "html");
			equals(doc.title, "A & B");
			equals(doc.head.firstElementChild.localName, "title");
			equals(doc.body.firstElementChild.className, "x");
			equals(doc.documentElement.ownerDocument, doc);
			equals(doc.ownerDocument, null);
			equals(doc.contentType, "text/html");
		});
		test("modes from the doctype", () -> {
			equals(Dom.parse("<p>").mode, Quirks);
			equals(Dom.parse('<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN">').mode, Quirks);
			equals(Dom.parse('<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN" "http://www.w3.org/TR/html4/loose.dtd">').mode, LimitedQuirks);
			equals(Dom.parse("<!doctype html>").mode, NoQuirks);
		});
		test("source offsets", () -> {
			var src = "<p id=a>one <b>two</b></p><!--c-->";
			var doc = Dom.parse(src);
			var p = doc.getElementById("a");
			equals(src.substring(p.start, p.end), "<p id=a>one <b>two</b></p>");
			var b = p.lastElementChild;
			equals(src.substring(b.start, b.end), "<b>two</b>");
			var text = p.firstChild;
			equals(src.substring(text.start, text.end), "one ");
			var comment = doc.body.lastChild;
			equals(src.substring(comment.start, comment.end), "<!--c-->");
			equals(doc.createElement("div").start, -1);
		});
		test("errors when asked for", () -> {
			var errors = [];
			Dom.parse("<!doctype html><p a=1 a=2>&#0;</x>", errors);
			equals([for (e in errors) e.code].slice(0, 2), ["duplicate-attribute", "null-character-reference"]);
			equals(errors[0].offset, 23);
		});
		test("fragments in their context", () -> {
			var doc = Dom.parse("");
			var td = Dom.parseFragment("<td>a<td>b", doc.createElement("tr"));
			equals([for (c in td.children) c.localName], ["td", "td"]);
			equals(Dom.parseFragment("<option>a<option>b", doc.createElement("select")).childElementCount, 2);
			var svg = Dom.parseFragment("<circle/><foreignObject><p>x</p></foreignObject>", doc.createElementNS(Namespaces.SVG, "svg"));
			equals(svg.firstElementChild.namespaceURI, Namespaces.SVG);
			equals(svg.lastElementChild.firstElementChild.namespaceURI, Namespaces.HTML);
			equals(Dom.parseFragment("<b>x</b>", doc.createElement("title")).textContent, "<b>x</b>");
			equals(td.ownerDocument, doc);
		});
		test("foreign content's names", () -> {
			var doc = Dom.parse("<svg viewbox='0 0 1 1'><lineargradient xlink:href='#a'/></svg><math definitionurl=x></math>");
			var svg = doc.body.firstElementChild;
			equals(svg.getAttribute("viewBox"), "0 0 1 1");
			var g = svg.firstElementChild;
			equals(g.localName, "linearGradient");
			equals(g.getAttributeNS(Namespaces.XLINK, "href"), "#a");
			equals(g.attributes.item(0).prefix, "xlink");
			equals(doc.body.lastElementChild.getAttribute("definitionURL"), "x");
		});
		test("SIMD/LUT tokenizer boundary cases across lanes", () -> {
			var tail = "yyyyyyyyyyyyyyyyyy";
			for (lane in 0...18) {
				var pad = StringTools.lpad("", "x", lane);
				// Text run + entity + CRLF + 2-byte UTF-16 string
				var doc = Dom.parse('<div   data-long-attr="$pad&amp;$tail"   data-uq=${pad}z$tail  >$pad\r\n$tail</div><p>あ$pad&lt;$tail</p>');
				var div = doc.body.firstElementChild;
				equals(div.getAttribute("data-long-attr"), pad + "&" + tail);
				equals(div.getAttribute("data-uq"), pad + "z" + tail);
				equals(div.textContent, pad + "\n" + tail);
				equals(doc.body.lastElementChild.textContent, "あ" + pad + "<" + tail);
			}
			// Attrs.decode with NUL -> U+FFFD and CRLF -> LF across SIMD boundaries
			var doc = Dom.parse('<span title="0123456789abcdef\x000123456789abcdef\r\n&amp;end"></span>');
			equals(doc.body.firstElementChild.getAttribute("title"), "0123456789abcdef\u{FFFD}0123456789abcdef\n&end");
		});
		test("template contents", () -> {
			var doc = Dom.parse("<template id=t><td>a</td></template>");
			var t:HTMLTemplateElement = cast doc.getElementById("t");
			equals(t.firstChild, null);
			equals(t.content.firstElementChild.localName, "td");
			notEquals(t.content.ownerDocument, doc);
			equals(t.innerHTML, "<td>a</td>");
		});
		test("a fragment's form controls and their groups", () -> {
			var doc = Dom.parse("<div id=d></div>"), d = doc.getElementById("d");
			d.innerHTML = "<form><input type=radio name=r checked><input type=radio name=r checked></form><select><option>a<option selected>b</select><template><input type=radio></template>";
			var radios = d.getElementsByTagName("input");
			equals((cast radios.item(0) : HTMLInputElement).checked, false);
			equals((cast radios.item(1) : HTMLInputElement).checked, true);
			equals((cast d.getElementsByTagName("select").item(0) : HTMLSelectElement).selectedIndex, 1);
			d.innerHTML = "<select><button><selectedcontent></selectedcontent></button><option>A<option selected>B</select>";
			equals(d.getElementsByTagName("selectedcontent").item(0).innerHTML, "B");
			d.innerHTML = "<p><b id=x>1<p>2</b>3";
			equals(doc.getElementById("x").innerHTML, "1");
			equals(d.innerHTML, "<p><b id=\"x\">1</b></p><p><b id=\"x\">2</b>3</p>");
		});
		test("an element's interface and kind by its tag's number, else by its name", () -> {
			var doc = Dom.parse("<div id=d></div>"), d = doc.getElementById("d");
			d.innerHTML = "<form><input type=RADIO name=r checked><input type=Radio name=r checked><input type=radios name=r checked></form><textarea></textarea><canvas></canvas><progress></progress><svg><style></style><input></svg>";
			var inputs = d.getElementsByTagName("input");
			equals([for (i in 0...3) (cast inputs.item(i) : HTMLInputElement).checked], [false, true, true]);
			equals(Std.isOfType(d.getElementsByTagName("textarea").item(0), HTMLTextAreaElement), true);
			equals(Std.isOfType(d.getElementsByTagName("canvas").item(0), HTMLCanvasElement), true);
			equals(Std.isOfType(doc.createElement("CANVAS"), HTMLCanvasElement), true);
			var flags = [for (n in ["progress", "style", "input"]) d.getElementsByTagName(n).item(n == "input" ? 3 : 0).nodeFlags];
			equals([flags[0] & Node.FLAG_CONTROL != 0, flags[1] & Node.FLAG_SHEET != 0, flags[2] & Node.FLAG_CONTROL != 0], [true, true, false]);
		});
		test("a template patches its markers' range", () -> {
			var doc = Dom.parse("<div id=d><?start name='a'?>old<?end?></div><template for=a><b>new</b></template>");
			equals(doc.getElementById("d").innerHTML, "<b>new</b>");
			var doc = Dom.parse("<p id=p>x<?marker name='m'?>y</p><template for=m>z</template>");
			equals(doc.getElementById("p").textContent, "xzy");
		});
		test("a select's selectedcontent shows its selected option", () -> {
			var doc = Dom.parse("<select><button><selectedcontent></selectedcontent></button><option>A<option selected>B</select>");
			var shown = doc.getElementsByTagName("selectedcontent").item(0);
			equals(shown.textContent, "B");
			doc.getElementsByTagName("option").item(0).setAttribute("selected", "");
			equals(shown.textContent, "A");
		});
		test("an option's selected and defaultSelected", () -> {
			var doc = Dom.parse("<select><button><selectedcontent></selectedcontent></button><option>A<option selected>B</select>");
			var options = doc.getElementsByTagName("option");
			var a:HTMLOptionElement = cast options.item(0), b:HTMLOptionElement = cast options.item(1);
			equals([a.selected, b.selected, a.defaultSelected, b.defaultSelected], [false, true, false, true]);
			a.selected = true;
			equals([a.selected, b.selected], [true, false]);
			equals(doc.getElementsByTagName("selectedcontent").item(0).textContent, "A");
			// (a is dirty now: its attribute no longer changes its selectedness; b's still does)
			a.defaultSelected = true;
			a.defaultSelected = false;
			equals([a.selected, a.hasAttribute("selected")], [true, false]);
			b.defaultSelected = false;
			b.defaultSelected = true;
			equals([a.selected, b.selected], [false, true]);
		});
		test("processing instructions' attributes", () -> {
			var pi:ProcessingInstruction = cast Dom.parse("<?start name='a&amp;b' n=\"2\"?>").firstChild;
			equals(pi.target, "start");
			equals(pi.getAttribute("name"), "a&b");
			equals(pi.getAttributeNames(), ["name", "n"]);
			pi.setAttribute("x", "<");
			equals(pi.data, "name=\"a&amp;b\" n=\"2\" x=\"&lt;\"");
			pi.data = "broken=";
			equals(pi.hasAttributes(), false);
		});
	});
	describe("tree", () -> {
		test("insert, remove, replace", () -> {
			var doc = Dom.parse("");
			var body = doc.body;
			var a = body.appendChild(doc.createElement("a"));
			var b = body.insertBefore(doc.createElement("b"), a);
			equals([for (c in body.childNodes) c.nodeName], ["B", "A"]);
			body.replaceChild(doc.createTextNode("t"), b);
			equals(body.firstChild.nodeType, Node.TEXT_NODE);
			body.removeChild(a);
			equals(a.parentNode, null);
			equals(body.childNodes.length, 1);
		});
		test("the spec's errors", () -> {
			var doc = Dom.parse("");
			var e:DOMException = throws(() -> doc.appendChild(doc.createElement("x")));
			equals(e.name, "HierarchyRequestError");
			e = throws(() -> doc.appendChild(doc.createTextNode("x")));
			equals(e.name, "HierarchyRequestError");
			e = throws(() -> doc.body.appendChild(doc.documentElement));
			equals(e.name, "HierarchyRequestError");
			e = throws(() -> doc.body.insertBefore(doc.createElement("i"), doc.head));
			equals(e.name, "NotFoundError");
			e = throws(() -> doc.body.removeChild(doc.head));
			equals(e.name, "NotFoundError");
			e = throws(() -> doc.createElement("1a"));
			equals(e.name, "InvalidCharacterError");
			e = throws(() -> doc.createElementNS(null, "x:y"));
			equals(e.name, "NamespaceError");
			e = throws(() -> doc.createCDATASection("x"));
			equals(e.name, "NotSupportedError");
			e = throws(() -> (cast doc.createTextNode("ab") : Text).splitText(3));
			equals(e.name, "IndexSizeError");
			var t:HTMLTemplateElement = cast doc.createElement("template");
			e = throws(() -> t.content.appendChild(t));
			equals(e.name, "HierarchyRequestError");
			equals(doc.createElement(":x").localName, ":x");
		});
		test("a fragment's children move", () -> {
			var doc = Dom.parse("");
			var f = doc.createDocumentFragment();
			f.append("a", doc.createElement("b"), "c");
			doc.body.appendChild(f);
			equals(f.childNodes.length, 0);
			equals(doc.body.innerHTML, "a<b></b>c");
		});
		test("adoption into another document", () -> {
			var a = Dom.parse("<p id=x title=t><template><i></i></template>"), b = Dom.parse("");
			var p = a.getElementById("x");
			b.body.appendChild(p);
			equals(p.ownerDocument, b);
			equals(p.getAttributeNode("title").ownerDocument, b);
			var t:HTMLTemplateElement = cast p.firstElementChild;
			notEquals(t.content.ownerDocument, a);
			notEquals(t.content.ownerDocument, b);
			equals(a.getElementById("x"), null);
		});
		test("clones", () -> {
			var doc = Dom.parse("<div id=a class=c><template><b>x</b></template>text</div>");
			var div = doc.getElementById("a");
			var shallow:Element = cast div.cloneNode();
			equals(shallow.childNodes.length, 0);
			equals(shallow.className, "c");
			var deep:Element = cast div.cloneNode(true);
			equals(deep.outerHTML, div.outerHTML);
			assert(deep.isEqualNode(div));
			assert(!deep.isSameNode(div));
			var other = Dom.parse("");
			var imported = other.importNode(div, true);
			equals(imported.ownerDocument, other);
			equals(div.ownerDocument, doc);
		});
		test("text", () -> {
			var doc = Dom.parse("<p id=p>a<b>b</b>c");
			var p = doc.getElementById("p");
			equals(p.textContent, "abc");
			p.appendChild(doc.createTextNode(""));
			p.appendChild(doc.createTextNode("d"));
			p.removeChild(p.childNodes.item(1));
			equals(p.childNodes.length, 4);
			p.normalize();
			equals(p.childNodes.length, 1);
			equals(p.textContent, "acd");
			var t:Text = cast p.firstChild;
			var rest = t.splitText(1);
			equals([t.data, rest.data, rest.wholeText], ["a", "cd", "acd"]);
			p.textContent = "x";
			equals(p.innerHTML, "x");
			t.appendData("!");
			t.insertData(0, "<");
			equals(t.data, "<a!");
		});
		test("positions", () -> {
			var doc = Dom.parse("<p><a></a><b><i></i></b></p>");
			var a = doc.getElementsByTagName("a").item(0), i = doc.getElementsByTagName("i").item(0), b = i.parentElement;
			equals(a.compareDocumentPosition(i), Node.DOCUMENT_POSITION_FOLLOWING);
			equals(i.compareDocumentPosition(a), Node.DOCUMENT_POSITION_PRECEDING);
			equals(i.compareDocumentPosition(b), Node.DOCUMENT_POSITION_CONTAINS | Node.DOCUMENT_POSITION_PRECEDING);
			equals(b.compareDocumentPosition(i), Node.DOCUMENT_POSITION_CONTAINED_BY | Node.DOCUMENT_POSITION_FOLLOWING);
			assert(doc.createElement("x").compareDocumentPosition(a) & Node.DOCUMENT_POSITION_DISCONNECTED != 0);
			assert(b.contains(i) && !i.contains(b) && b.contains(b));
		});
		test("ParentNode and ChildNode", () -> {
			var doc = Dom.parse("<p id=p><b></b>");
			var p = doc.getElementById("p"), b = p.firstElementChild;
			b.before("1");
			b.after(doc.createElement("i"), "2");
			p.prepend("0");
			equals(p.innerHTML, "01<b></b><i></i>2");
			b.replaceWith("x");
			equals(p.innerHTML, "01x<i></i>2");
			p.lastElementChild.remove();
			p.replaceChildren("y", doc.createElement("u"));
			equals(p.innerHTML, "y<u></u>");
			p.moveBefore(p.lastChild, p.firstChild);
			equals(p.innerHTML, "<u></u>y");
			equals(p.childElementCount, 1);
		});
	});
	describe("attributes", () -> {
		test("names and namespaces", () -> {
			var doc = Dom.parse("");
			var e = doc.createElement("div");
			e.setAttribute("DATA-X", "1");
			equals(e.getAttributeNames(), ["data-x"]);
			equals(e.getAttribute("Data-X"), "1");
			e.setAttributeNS(Namespaces.XLINK, "xlink:href", "#a");
			equals(e.getAttributeNS(Namespaces.XLINK, "href"), "#a");
			equals(e.attributes.length, 2);
			assert(e.toggleAttribute("hidden"));
			assert(!e.toggleAttribute("hidden"));
			assert(e.toggleAttribute("hidden", true));
			e.removeAttribute("data-x");
			equals(e.hasAttribute("data-x"), false);
			var a = doc.createAttribute("title");
			a.value = "t";
			equals(e.setAttributeNode(a), null);
			equals(e.getAttribute("title"), "t");
			a.value = "u";
			equals(e.getAttribute("title"), "u");
			var other = doc.createElement("p");
			var err:DOMException = throws(() -> other.setAttributeNode(a));
			equals(err.name, "InUseAttributeError");
			e.removeAttributeNode(a);
			equals(a.ownerElement, null);
			err = throws(() -> e.setAttributeNS(null, "xmlns", "x"));
			equals(err.name, "NamespaceError");
		});
		test("classList, id, className", () -> {
			var doc = Dom.parse("<p id=p class='a  b a'>");
			var p = doc.getElementById("p");
			equals(p.classList.length, 2);
			p.classList.add("c");
			p.classList.remove("a");
			equals(p.className, "b c");
			assert(!p.classList.toggle("b"));
			assert(p.classList.replace("c", "d"));
			equals(p.className, "d");
			p.id = "q";
			equals(doc.getElementById("q"), p);
			var err:DOMException = throws(() -> p.classList.add("a b"));
			equals(err.name, "InvalidCharacterError");
		});
		test("namespace lookups", () -> {
			var doc = Dom.parse("<svg xmlns:xlink='http://www.w3.org/1999/xlink'><g></g></svg>");
			var g = doc.getElementsByTagName("g").item(0);
			equals(g.lookupNamespaceURI(null), Namespaces.SVG);
			equals(g.lookupNamespaceURI("xlink"), Namespaces.XLINK);
			equals(g.lookupPrefix(Namespaces.XLINK), "xlink");
			assert(g.isDefaultNamespace(Namespaces.SVG));
			equals(doc.body.lookupNamespaceURI("xml"), Namespaces.XML);
		});
	});
	describe("collections", () -> {
		test("live", () -> {
			var doc = Dom.parse("<div class='x y'></div><p class=x></p>");
			var divs = doc.getElementsByTagName("DIV"), xs = doc.getElementsByClassName("x"), kids = doc.body.children, nodes = doc.body.childNodes;
			equals([divs.length, xs.length, kids.length, nodes.length], [1, 2, 2, 2]);
			doc.body.appendChild(doc.createElement("div"));
			doc.body.firstElementChild.className = "";
			equals([divs.length, xs.length, kids.length, nodes.length], [2, 1, 3, 3]);
			equals(doc.getElementsByClassName("x y").length, 0);
			equals(doc.getElementsByTagNameNS(Namespaces.HTML, "p").item(0).localName, "p");
			equals([for (e in kids) e.localName], ["div", "p", "div"]);
			kids.item(1).id = "n";
			equals(kids.namedItem("n"), kids.item(1));
		});
	});
	describe("serialization", () -> {
		test("the fragment serialization algorithm", () -> {
			var doc = Dom.parse("<p title='a\"b&amp;'>x&nbsp;&lt;&gt;&amp;<br><script>a<b</script><style>&amp;</style><svg><path/></svg><!--c--><?p d?>");
			equals(doc.body.innerHTML,
				'<p title="a&quot;b&amp;">x&nbsp;&lt;&gt;&amp;<br><script>a<b</script><style>&amp;</style><svg><path></path></svg><!--c--><?p d?></p>');
			equals(Dom.serialize(Dom.parse("<!doctype html>")), "<!DOCTYPE html><html><head></head><body></body></html>");
			var br = doc.createElement("br");
			br.appendChild(doc.createTextNode("x"));
			equals(br.innerHTML, "");
			equals(br.outerHTML, "<br>");
		});
		test("innerHTML and outerHTML set", () -> {
			var doc = Dom.parse("<div id=d></div>");
			var d = doc.getElementById("d");
			d.innerHTML = "<td>no<b>yes";
			equals(d.innerHTML, "no<b>yes</b>");
			d.firstElementChild.outerHTML = "<i>1</i><u>2</u>";
			equals(d.innerHTML, "no<i>1</i><u>2</u>");
			var t:HTMLTemplateElement = cast doc.createElement("template");
			t.innerHTML = "<tr><td>x";
			equals(t.content.firstElementChild.localName, "tr");
		});
	});
	describe("focus", () -> {
		test("focus and blur: activeElement, the events in order", () -> {
			var doc = Dom.parse("<input id=a><button id=b>B</button><div id=c>C</div>");
			var a:HTMLInputElement = cast doc.getElementById("a"), b = doc.getElementById("b"), c = doc.getElementById("c");
			var log = [];
			for (type in ["focus", "blur", "focusin", "focusout", "change"])
				doc.addEventListener(type, e -> log.push(type + " " + (cast e.target : Element).id + (e.isTrusted ? "" : " untrusted")), true);
			equals(doc.activeElement == doc.body, true);
			a.focus();
			b.focus();
			c.focus();
			equals([doc.activeElement.id, Std.string((a.state & ElementState.FOCUS) != 0), Std.string((b.state & ElementState.FOCUS) != 0)], ["b", "false", "true"]);
			b.blur();
			equals(log, ["focus a", "focusin a", "blur a", "focusout a", "focus b", "focusin b", "blur b", "focusout b"]);
			equals(doc.activeElement == doc.body, true);
		});
		test("tabIndex: the attribute's, else 0 for what takes the focus by itself; a tabindex makes any element focusable", () -> {
			var doc = Dom.parse("<a id=a href=#>a</a><span id=s>s</span><input id=i disabled><details><summary id=m>m</summary></details>");
			equals([for (id in ["a", "s", "i", "m"]) doc.getElementById(id).tabIndex], [0, -1, 0, 0]);
			var s = doc.getElementById("s");
			s.focus();
			equals(doc.focused, null);
			s.tabIndex = -1;
			equals(s.getAttribute("tabindex"), "-1");
			s.focus();
			equals(doc.focused == s, true);
			doc.getElementById("i").focus();
			equals(doc.focused == s, true);
		});
		test("the focused element removed: the viewport focused, no events; focused again once back", () -> {
			var doc = Dom.parse("<div id=p><input id=a></div><div id=q></div>");
			var a = doc.getElementById("a"), blurs = 0;
			a.addEventListener("blur", _ -> blurs++);
			a.focus();
			doc.getElementById("q").append(doc.getElementById("p"));
			equals([doc.focused == null, (a.state & ElementState.FOCUS_WITHIN) == 0, blurs == 0], [true, true, true]);
			a.focus();
			equals(doc.activeElement == a, true);
		});
	});
	describe("activation", () -> {
		function click(el:Element):Bool
			return @:privateAccess el.dispatch(new MouseEvent("click", {bubbles: true, cancelable: true}));
		test("a checkbox toggled before the click's listeners, back when one cancels it, then input and change", () -> {
			HtmlActivation.use();
			var doc = Dom.parse("<input type=checkbox id=c>");
			var c:HTMLInputElement = cast doc.getElementById("c"), log = [];
			for (type in ["click", "input", "change"]) c.addEventListener(type, e -> log.push(type + " " + c.checked));
			click(c);
			var cancel = (e:Event) -> e.preventDefault();
			c.addEventListener("click", cancel);
			click(c);
			equals(log, ["click true", "input true", "change true", "click false"]);
			equals(c.checked, true);
		});
		test("a radio checked, its group's other unchecked, none when it was", () -> {
			HtmlActivation.use();
			var doc = Dom.parse("<input type=radio name=g id=a checked><input type=radio name=g id=b>");
			var a:HTMLInputElement = cast doc.getElementById("a"), b:HTMLInputElement = cast doc.getElementById("b"), changes = 0;
			doc.addEventListener("change", _ -> changes++);
			click(b);
			click(b);
			equals([a.checked, b.checked], [false, true]);
			equals(changes, 1);
		});
		test("a form's buttons: submit with its submitter, reset back to the defaults", () -> {
			HtmlActivation.use();
			var doc = Dom.parse("<form id=f><input id=t value=v><select id=s><option>1<option selected>2</select><button id=go>Go</button><input type=reset id=r></form>");
			var t:HTMLInputElement = cast doc.getElementById("t"), s:HTMLSelectElement = cast doc.getElementById("s"), log = [];
			doc.addEventListener("submit", e -> log.push("submit " + (cast (cast e : SubmitEvent).submitter : Element).id));
			doc.addEventListener("reset", e -> log.push("reset"));
			t.value = "changed";
			s.selectedIndex = 0;
			click(doc.getElementById("go"));
			click(doc.getElementById("r"));
			equals(log, ["submit go", "reset"]);
			equals([t.value, s.value], ["v", "2"]);
			equals([for (e in Forms.elements(doc.getElementById("f")).elements()) e.id], ["t", "s", "go", "r"]);
		});
	});
	describe("shadow", () -> {
		test("slots given the host's children by name; an event retargeted past the shadow root", () -> {
			var doc = Dom.parse("<div id=h><b slot=x id=b>b</b><i id=i>i</i></div>");
			var host = doc.getElementById("h");
			var s = host.attachShadow({mode: "open"});
			s.innerHTML = "<slot name=x id=sx></slot><p id=p><slot id=sd></slot></p>";
			var sx = s.getElementById("sx"), sd = s.getElementById("sd"), p = s.getElementById("p");
			equals([for (n in Slots.assigned(sx)) (cast n : Element).id].join(","), "b");
			equals(doc.getElementById("i").assignedSlot == sd, true);
			var seen = [];
			doc.body.addEventListener("x", e -> seen.push("body:" + (cast e.target : Element).id));
			p.addEventListener("x", e -> seen.push("p:" + (cast e.target : Element).id));
			doc.getElementById("i").dispatchEvent(new Event("x", {bubbles: true, composed: true}));
			p.dispatchEvent(new Event("x", {bubbles: true, composed: true}));
			p.dispatchEvent(new Event("x", {bubbles: true}));
			equals(seen.join(" "), "p:i body:i p:p body:h p:p");
			equals(p.getRootNode() == s && p.getRootNode(true) == doc && p.isConnected, true);
			doc.getElementById("b").setAttribute("slot", "y");
			equals(Slots.assigned(sx).length, 0);
		});
		test("a declarative shadow root, serialized back", () -> {
			TreeBuilder.declarative = Slots.declarative;
			var doc = Dom.parse("<div id=h><template shadowrootmode=open shadowrootserializable><slot></slot></template>x</div>");
			var host = doc.getElementById("h");
			equals(host.shadowRoot != null && host.childNodes.length == 1, true);
			equals(Serializer.html(host, true, []), '<template shadowrootmode="open" shadowrootserializable=""><slot></slot></template>x');
			equals(Dom.parse("<div><template shadowrootmode=open></template></div>", null, false).body.innerHTML,
				'<div><template shadowrootmode="open"></template></div>');
		});
	});
	describe("xpath", () -> {
		function ids(x:String, at:Node):String
			return switch XPath.parse(x).evaluate(at) {
				case Nodes(n): [for (e in n) e.nodeType == Node.ELEMENT_NODE ? (cast e : Element).id : e.nodeName].join(",");
				case v: XPath.str(v);
			}
		test("paths, axes, predicates and functions; HTML's names case-insensitive", () -> {
			var doc = Dom.parse("<div id=a><p id=b class=x>one</p><p id=c>two<b id=d hx-on:click=go>three</b></p></div><span id=e lang=en-GB>four</span>");
			equals(ids("//P", doc), "b,c");
			equals(ids("//p[2]/b", doc), "d");
			equals(ids("//p[@class='x']/following-sibling::*", doc), "c");
			equals(ids("//b/ancestor::*[1]", doc), "c");
			equals(ids("(//b/ancestor::*)[1]", doc), "");
			equals(ids("count(//p) + 1", doc), "3");
			equals(ids("string(//p[1])", doc), "one");
			equals(ids("normalize-space(concat(' a ', //b, '  '))", doc), "a three");
			equals(ids("//*[lang('en')]", doc), "e");
			equals(ids("//p[last()]/text()", doc), "#text");
			equals(ids("substring('12345', 1.5, 2.6)", doc), "234");
			equals(ids("//p[1] | //span", doc), "b,e");
		});
		test("htmx's hx-on query: elements by an attribute's name", () -> {
			var doc = Dom.parse("<div id=a><p id=b data-hx-on-x=1></p><b id=d hx-on:click=go>three</b><i id=f>no</i></div>");
			equals(ids('.//*[@*[ starts-with(name(), "hx-on:") or starts-with(name(), "data-hx-on:") or starts-with(name(), "hx-on-") or starts-with(name(), "data-hx-on-") ]]',
				doc.getElementById("a")), "b,d");
		});
		test("not an expression: a SyntaxError", () -> {
			var name = try {
				XPath.parse("//p[");
				"none";
			} catch (e:DOMException) e.name;
			equals(name, "SyntaxError");
		});
	});
	describe("properties", () -> {
		test("generated markup parsed, serialized and parsed again: the same tree", () -> property(MARKUP, html -> {
			var doc = Dom.parse(html);
			// (the one place the spec's serialization leaves a tree it read
			// otherwise: a pre, textarea or listing's first newline, which the
			// parser drops and the serializer does not write back)
			assume(!leadingNewline(doc));
			var again = Dom.parse(Dom.serialize(doc));
			equals(tree(again), tree(doc));
		}, {cases: 300}));
		test("markup written a character at a time: the same tree", () -> property(MARKUP, html -> {
			html = "&ampx&notit;&#65&" + html + "<!--a--!><p a=&lt b='&amp' C>\r\n&am";
			var doc = Document.html();
			var writer = TreeBuilder.writer(doc);
			for (i in 0...html.length) writer.write(html.charAt(i));
			writer.close();
			equals(tree(doc), tree(Dom.parse(html)));
		}, {cases: 100}));
		test("mutated pages parse without throwing, in bounded time", () -> property(mutated(pages()), b -> {
			// (a byte a character: a mutated page is seldom UTF-8)
			var html = [for (i in 0...b.length) String.fromCharCode(b.get(i))].join("");
			var t0 = haxe.Timer.stamp();
			var doc = Dom.parse(html);
			Dom.serialize(doc);
			var ms = (haxe.Timer.stamp() - t0) * 1000;
			assert(ms < 1000, '${Math.round(ms)} ms for ${html.length} characters');
		}, {cases: 100, seconds: 5, limit: 10, memory: 256}));
	});
	describe("conformance fixes", () -> {
		test("ProcessingInstruction XML Name/Char validation and pseudo-attributes", () -> {
			var doc = new Document();
			var pi = doc.createProcessingInstruction("xml-stylesheet", 'href="a.css" type="text/css"');
			equals(pi.getAttribute("href"), "a.css");
			equals(pi.getAttribute("type"), "text/css");
			equals(pi.getAttributeNames().join(","), "href,type");
			pi.setAttribute("title", "Main &amp; Co");
			equals(pi.getAttribute("title"), "Main &amp; Co");
			equals(Names.isXmlName("foo-bar_1.2"), true);
			equals(Names.isXmlName("1bad"), false);
			equals(Names.isXmlChars("ok\t\n\r"), true);
			equals(Names.isXmlChars(String.fromCharCode(0x0B)), false);
			// duplicate pseudo-attributes reject parsing
			var dup = doc.createProcessingInstruction("t", 'a="1" a="2"');
			equals(dup.hasAttributes(), false);
			// invalid numeric character reference rejects parsing
			var badRef = doc.createProcessingInstruction("t", 'a="&#x0;"');
			equals(badRef.hasAttributes(), false);
			// valid character reference decodes
			var goodRef = doc.createProcessingInstruction("t", 'a="&#65;&#x42;"');
			equals(goodRef.getAttribute("a"), "AB");
		});
		test("CharacterData.substringData handles overflow counts", () -> {
			var doc = new Document();
			var t = doc.createTextNode("abcdef");
			equals(t.substringData(2, 100), "cdef");
			equals(t.substringData(2, 0), "");
			equals(t.substringData(6, 0), "");
		});
		test("DOMTokenList.replace checks SyntaxError before InvalidCharacterError", () -> {
			var doc = new Document();
			var el = doc.createElement("div");
			el.className = "a b";
			var err = try {
				el.classList.replace("a b", "");
				"none";
			} catch (e:DOMException) e.name;
			equals(err, "SyntaxError");
			equals(el.classList.replace("a", "c"), true);
			equals(el.className, "c b");
		});
		test("Range migrates between documents on node adoption", () -> {
			var doc1 = new Document();
			var doc2 = new Document();
			var div = doc1.createElement("div");
			div.appendChild(doc1.createTextNode("hello"));
			var r = doc1.createRange();
			r.setStart(div.firstChild, 1);
			r.setEnd(div.firstChild, 4);
			doc2.adoptNode(div);
			// modifying the adopted text node updates the live range in doc2
			(cast div.firstChild : CharacterData).deleteData(0, 2);
			equals(r.startOffset, 0);
			equals(r.endOffset, 2);
		});
		test("NodeIterator retargets when filter removes candidate", () -> {
			var doc = Dom.parse("<div><p id=a></p><p id=b></p><p id=c></p></div>");
			var root = doc.body.firstElementChild;
			var it = doc.createNodeIterator(root, NodeFilter.SHOW_ELEMENT, n -> {
				if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).id == "b") {
					n.parentNode.removeChild(n);
					return NodeFilter.FILTER_REJECT;
				}
				return NodeFilter.FILTER_ACCEPT;
			});
			var seen = [];
			var cur = it.nextNode();
			while (cur != null) {
				seen.push((cast cur : Element).id);
				cur = it.nextNode();
			}
			equals(seen.join(","), ",a,c");
		});
		test("MutationObserver transient observers track detached subtrees until notify", () -> {
			var doc = Dom.parse("<div id=r><p id=a><span id=b></span></p></div>");
			var r = doc.getElementById("r");
			var a = doc.getElementById("a");
			var b = doc.getElementById("b");
			var got:Array<String> = [];
			var mo = new MutationObserver((recs, _) -> {
				for (rec in recs) got.push(rec.type + ":" + (cast rec.target : Element).id);
			});
			mo.observe(r, {childList: true, attributes: true, subtree: true});
			r.removeChild(a);
			b.setAttribute("x", "1");
			MutationObserver.notify();
			equals(got.join(","), "childList:r,attributes:b");
			// After notify, transient observer is cleaned up
			got = [];
			b.setAttribute("x", "2");
			MutationObserver.notify();
			equals(got.length, 0);
		});
		test("AbortSignal.abort preserves explicit null reason", () -> {
			var sNull = AbortSignal.abort(null, false);
			equals(sNull.aborted, true);
			equals(sNull.reason, null);
			var sDef = AbortSignal.abort(null, true);
			equals(sDef.aborted, true);
			equals(sDef.reason != null, true);
		});
		test("Document.getElementsByName, adoptNode ShadowRoot rejection, cloneNode URL", () -> {
			var doc = Dom.parse('<input name="x"><div name="x"></div><span name="y"></span>');
			doc.url = "https://example.test/page";
			var list = doc.getElementsByName("x");
			equals(list.length, 2);
			var host = doc.createElement("div");
			var sr = host.attachShadow({mode: "open"});
			var err = try {
				doc.adoptNode(sr);
				"none";
			} catch (e:DOMException) e.name;
			equals(err, "HierarchyRequestError");
			var cloned:Document = cast doc.cloneNode(false);
			equals(cloned.url, "https://example.test/page");
		});
		test("XPath string(), round(), and substring() edge cases", () -> {
			var doc = Dom.parse("<div>text</div>");
			equals(XPath.str(XPath.parse("round(-0.5)").evaluate(doc)), "0");
			equals(XPath.str(XPath.parse("round(-1.5)").evaluate(doc)), "-1");
			equals(XPath.str(XPath.parse("substring('abc', 1, 0 div 0)").evaluate(doc)), "");
			equals(XPath.str(XPath.parse("substring('abc', -1 div 0, 1 div 0)").evaluate(doc)), "");
			equals(XPath.str(XPath.parse("substring('abc', 0, 3)").evaluate(doc)), "ab");
		});
		test("manual slot assignment across shadow roots and re-insertion", () -> {
			var doc = Dom.parse("<div id=h1><span id=a></span></div><div id=h2></div>");
			var h1 = doc.getElementById("h1"), h2 = doc.getElementById("h2");
			var a = doc.getElementById("a");
			var b = doc.createElement("span");
			var sr1 = h1.attachShadow({mode: "open", slotAssignment: "manual"});
			var sr2 = h2.attachShadow({mode: "open", slotAssignment: "manual"});
			var s1 = doc.createElement("slot"), s2 = doc.createElement("slot");
			sr1.appendChild(s1);
			sr2.appendChild(s2);
			// Assign b before it is a child of h1; inserting b later reveals the assignment
			Slots.assignManually(s1, [a, b]);
			equals(Slots.assigned(s1).length, 1);
			h1.appendChild(b);
			equals(Slots.assigned(s1).length, 2);
			equals(Slots.assignedSlot(b), s1);
			// Reassigning a to a slot in another shadow root removes it from s1
			Slots.assignManually(s2, [a]);
			equals(Slots.assigned(s1).length, 1);
			equals(Slots.assignedSlot(a), null);
			// Re-inserting b after temporary removal preserves manual assignment
			h2.appendChild(b);
			equals(Slots.assigned(s1).length, 0);
			h1.appendChild(b);
			equals(Slots.assigned(s1).length, 1);
			equals(Slots.assignedSlot(b), s1);
		});
		test("declarative shadow root shadowrootslotassignment", () -> {
			TreeBuilder.declarative = Slots.declarative;
			var doc = Dom.parse('<div id=m><template shadowrootmode="open" shadowrootslotassignment="manual"><slot></slot></template></div>');
			var m = doc.getElementById("m");
			var sr = m.shadowRoot;
			equals(sr != null, true);
			equals(sr.slotAssignment, "manual");
		});
		test("Selection in shadow DOM, getComposedRanges, and flat-tree containsNode", () -> {
			var doc = Dom.parse('<div id=c>a<div id=host><span id=unassigned>x</span></div>b</div>');
			var c = doc.getElementById("c"), host = doc.getElementById("host"), unassigned = doc.getElementById("unassigned");
			var sr = host.attachShadow({mode: "closed"});
			sr.innerHTML = "<p>hello</p>";
			var shadowText = sr.firstChild.firstChild;
			var sel = doc.getSelection();
			// Selection inside shadow tree + getComposedRanges rescoping
			sel.setBaseAndExtent(shadowText, 1, shadowText, 4);
			equals(sel.direction, "forward");
			equals(sel.isCollapsed, false);
			var composed = sel.getComposedRanges([sr]);
			equals(composed.length, 1);
			equals(composed[0].startContainer, shadowText);
			equals(composed[0].startOffset, 1);
			equals(composed[0].endOffset, 4);
			var rescoped = sel.getComposedRanges([]);
			equals(rescoped[0].startContainer, c);
			equals(rescoped[0].startOffset, 1);
			equals(rescoped[0].endContainer, c);
			equals(rescoped[0].endOffset, 2);
			// Cross-shadow selection collapses ordinary range, preserves composed range and direction
			sel.setBaseAndExtent(shadowText, 2, c, 2);
			equals(sel.direction, "forward");
			equals(sel.isCollapsed, true);
			var cross = sel.getComposedRanges([sr]);
			equals(cross[0].startContainer, shadowText);
			equals(cross[0].startOffset, 2);
			equals(cross[0].endContainer, c);
			equals(cross[0].endOffset, 2);
			// containsNode excludes unassigned light-DOM children of a shadow host
			sel.selectAllChildren(host);
			equals(sel.containsNode(unassigned), false);
		});
		test("Selection.modify logical, bidi visual, word, and editing boundaries", () -> {
			var doc = Dom.parse('<div id=ltr dir=ltr>Hello \u05D0\u05D1\u05D2\u05D3\u05D4\u05D5 World</div><div id=ed contenteditable>one two</div>');
			var sel = doc.getSelection();
			var text = doc.getElementById("ltr").firstChild;
			sel.collapse(text, 7);
			for (_ in 0...3) sel.modify("move", "right", "character");
			equals(sel.focusOffset, 14);
			for (_ in 0...3) sel.modify("extend", "left", "character");
			equals(sel.anchorOffset, 14);
			equals(sel.focusOffset, 7);
			// Editing host boundary clamping
			var ed = doc.getElementById("ed");
			sel.collapse(ed.firstChild, 1);
			sel.modify("move", "forward", "lineboundary");
			equals(sel.focusNode, ed.firstChild);
			equals(sel.focusOffset, 7);
			sel.modify("extend", "backward", "word");
			equals(sel.focusOffset, 4);
		});
	});
}

// the tree as text: each node's kind, name and data, its attributes, by depth
private function tree(root:Node):String {
	var out = new StringBuf();
	var n = root.firstChild, depth = 1;
	function walk(n:Node, depth:Int) {
		out.add("".lpad(" ", depth));
		switch n.nodeType {
			case Node.ELEMENT_NODE:
				var e:Element = cast n;
				out.add('<${e.namespaceURI} ${e.localName}');
				for (a in e.attributes)
					out.add(' ${a.namespaceURI}:${a.localName}=${a.value}');
				out.add(">\n");
				if (e is HTMLTemplateElement) {
					var c = (cast e : HTMLTemplateElement).content.firstChild;
					while (c != null) {
						walk(c, depth + 2);
						c = c.nextSibling;
					}
				}
			case _:
				out.add(n.nodeName + " " + n.nodeValue + "\n");
		}
		var c = n.firstChild;
		while (c != null) {
			walk(c, depth + 1);
			c = c.nextSibling;
		}
	}
	while (n != null) {
		walk(n, depth);
		n = n.nextSibling;
	}
	return out.toString();
}

private function leadingNewline(doc:Document):Bool {
	for (name in ["pre", "textarea", "listing"])
		for (e in doc.getElementsByTagName(name))
			if (e.firstChild != null && e.firstChild.nodeType == Node.TEXT_NODE && (cast e.firstChild : Text).data.startsWith("\n")) return true;
	return false;
}

// (well-nested markup of the parser's hard parts: implied end tags,
// tables, lists, selects, raw text, foreign content, templates, comments,
// references, attributes in any case and quoting)
private final TEXT:Gen<String> = pick(["a", " ", "\n", "b c", "&amp;", "&lt;x&gt;", "&nbsp;", "&#x1F600;", "\u{E9}", "<", ">", "&", "\"", "\t"]);

private final ATTR:Gen<String> = c -> {
	var name = c.draw(pick(["id", "class", "title", "data-x", "Lang", "hidden"]));
	var value = c.draw(pick(["", "v", "a b", "x&amp;y", "\"q\"", "<>", "'"]));
	switch c.draw(int(0, 3)) {
		case 0: ' $name';
		case 1: ' $name="${value.replace("\"", "&quot;")}"';
		case 2: ' $name=\'${value.replace("'", "&#39;")}\'';
		case _: " " + name + "=" + unquotable(value);
	}
};

private function unquotable(v:String):String
	return v == "" || ~/[\s"'=<>`&]/.match(v) ? "x" : v;

private final FLOW:Gen<String> = recursive(TEXT, inner -> c -> {
	var kids = [for (_ in 0...c.draw(int(0, 3))) c.draw(inner)].join("");
	var attrs = [for (_ in 0...c.draw(int(0, 2))) c.draw(ATTR)].join("");
	switch c.draw(int(0, 13)) {
		case 0: '<div$attrs>$kids</div>';
		case 1: '<p$attrs>${c.draw(TEXT)}<b>$kids</b></p>';
		case 2: '<ul><li$attrs>$kids<li>${c.draw(TEXT)}</ul>';
		case 3: '<table$attrs><caption>${c.draw(TEXT)}</caption><tr><td>$kids<td>${c.draw(TEXT)}</table>';
		case 4: '<select$attrs><option>${c.draw(TEXT)}<option selected>${c.draw(TEXT)}</select>';
		case 5: '<span$attrs>$kids</span>';
		case 6: '<!--${c.draw(TEXT).replace("-", "")}-->';
		case 7: '<pre>x${c.draw(TEXT)}</pre>';
		case 8: '<svg viewBox="0 0 1 1"><circle r=1 /><foreignObject><div>$kids</div></foreignObject></svg>';
		case 9: '<math><mi>x</mi><mtext>$kids</mtext></math>';
		case 10: '<template><tr><td>${c.draw(TEXT)}</template>';
		case 11: '<textarea>x${c.draw(TEXT)}</textarea><script>if (a < b) x = "</p>"</script>';
		case 12: '<dl><dt>${c.draw(TEXT)}<dd>$kids</dl>';
		case _: '<a href=#$attrs>${c.draw(TEXT)}</a><em>$kids</em><br>';
	}
}, 4);

private final MARKUP:Gen<String> = c -> {
	var doctype = c.draw(pick(["", "<!doctype html>", '<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN">']));
	var head = c.draw(pick(["", "<title>t</title>", "<meta charset=utf-8><style>p{}</style>"]));
	doctype + head + [for (_ in 0...c.draw(int(0, 6))) c.draw(FLOW)].join("");
};

// (the robustness property's seeds: the repository's pages, the tree construction tests)
private function pages():Map<String, haxe.io.Bytes> {
	var out = new Map<String, haxe.io.Bytes>();
	for (p in ["helder/tools/cli/page.html"])
		if (sys.FileSystem.exists(p)) out.set(p, sys.io.File.getBytes(p));
	var dir = "tests/dom/fixtures/tree-construction";
	if (sys.FileSystem.exists(dir))
		for (f in sys.FileSystem.readDirectory(dir))
			if (sys.FileSystem.stat('$dir/$f').size <= 65536) out.set('$dir/$f', sys.io.File.getBytes('$dir/$f'));
	return out;
}
