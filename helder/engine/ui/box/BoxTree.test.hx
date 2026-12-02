package helder.engine.ui.box;

import helder.engine.css.CssCascade;
import helder.engine.dom.Dom;
import helder.tools.test.Gen;
import helder.tools.test.Test;

using StringTools;

// The box tree: displays, anonymous blocks around inline runs (white
// space alone dropped), inline boxes split around blocks, none and
// contents, generated content and counters (helder.engine.css's CssCounters),
// markers, replaced elements.
// Then properties: a block container's children are all block-level or
// all inline-level, and the text runs keep the document's text in order.
function tests() {
	describe("BoxTree", () -> {
		test("displays and anonymous blocks", () -> {
			equals(tree('<div>a<p>b</p> <span>c</span></div>'), [
				"Block html", "  Block body", "    Block div", "      Block", '        Text "a"', "      Block p", '        Text "b"', "      Block",
				'        Text " "', "        Inline span", '          Text "c"'
			].join("\n"));
			// (white space alone between blocks: no anonymous block)
			equals(tree('<div>\n  <p>a</p>\n  <p>b</p>\n</div>').split("\n").filter(l -> l.trim() == "Block").length, 0);
		});
		test("none and contents", () -> {
			equals(tree('<div style="display:none">x</div><div style="display:contents"><i>y</i></div>'), [
				"Block html", "  Block body", "    Inline i", '      Text "y"'
			].join("\n"));
		});
		test("an inline box split around a block", () -> {
			var t = build('<span id=s>a<div>b</div>c</span>');
			var body = t.root.first;
			var kids = body.children();
			equals(kids.length, 3);
			equals(kids[1].kind, Block);
			var first = kids[0].first, last = kids[2].first;
			equals(first.kind, Inline);
			equals(first.flags & (Box.NO_START | Box.NO_END), Box.NO_END);
			equals(last.flags & (Box.NO_START | Box.NO_END), Box.NO_START);
			equals(kids[1].first.kind, Text);
		});
		test("inline blocks, replaced elements, containers", () -> {
			var t = build('<span style="display:inline-block">a</span><img src=x.png><div style="display:flex">b</div><br>', url -> new helder.core.Bitmap(3, 4));
			var kinds = [for (b in t.root.first.children()) [for (c in b.children()) c.kind.toString()]];
			// (a flex container's text: an anonymous block, its item)
			equals(Std.string(kinds), "[[InlineBlock,InlineReplaced],[Block],[Break]]");
			equals(t.root.first.children()[1].kind, Container);
			equals(t.root.first.first.last.image.height, 4);
			equals(t.pending.length, 0);
		});
		test("generated content: strings, attr(), counters, quotes", () -> {
			var t = build('<style>ol { counter-reset: n } li { counter-increment: n } li::before { content: counter(n, upper-roman) "." attr(id) } q::before { content: open-quote } q::after { content: close-quote }</style><ol><li id=a>x</li><li id=b>y</li></ol><q>z</q>');
			var texts = [];
			function walk(b:Box) {
				if (b.kind == Inline && b.pseudo == "before") texts.push([for (c in b.children()) c.text].join(""));
				for (c in b.children()) walk(c);
			}
			walk(t.root);
			equals(texts, ["I.a", "II.b", "“"]);
		});
		test("list markers", () -> {
			var t = build('<ol><li>a</li><li style="list-style-position:inside">b</li></ol><ul><li>c</li></ul>');
			var markers = [];
			function walk(b:Box) {
				if (b.pseudo == "marker" && b.kind == Inline) markers.push(b.first.text + (b.flags & Box.OUTSIDE != 0 ? " outside" : ""));
				for (c in b.children()) walk(c);
			}
			walk(t.root);
			equals(markers, ["1.  outside", "2. ", "•  outside"]);
		});
		test("boxes of one computed style share their BoxStyle and InlineStyle", () -> {
			var t = build('<p><a>x</a> <a>y</a> <a style="color:red">z</a></p>');
			var as = t.root.first.first.children().filter(b -> b.kind == Inline);
			equals(as.length, 3);
			assert(as[0].style == as[1].style);
			assert(as[0].style != as[2].style);
			assert(BoxInline.of(as[0], 100) == BoxInline.of(as[1], 100));
			assert(BoxInline.of(as[0], 100) != BoxInline.of(as[0], 200));
		});
		test("::first-letter: the first letter and the punctuation around it, through inline boxes", () -> {
			function letters(html:String):Array<String> {
				var out = [];
				function walk(b:Box) {
					if (b.pseudo == "first-letter") out.push(b.kind.toString() + " " + [for (c in b.children()) c.text].join(""));
					for (c in b.children()) walk(c);
				}
				walk(build(html).root);
				return out;
			}
			equals(letters('<style>p::first-letter { color: red }</style><p>  "(T)" est</p>'), ["Inline \"(T)\""]);
			equals(letters('<style>div::first-letter { color: red }</style><div><span><b>x</b>yz</span></div>'), ["Inline x"]);
			equals(letters('<style>div::first-letter { float: left }</style><div><p>Hi</p></div>'), ["Block H"]);
			// (none past an atomic inline or a break that comes first, none without rules)
			equals(letters('<style>p::first-letter { color: red }</style><p><img>x</p><p><br>y</p>'), []);
			equals(letters('<p>x</p>'), []);
			assert(Punctuation.is("(".code) && Punctuation.is(0x201C) && !Punctuation.is("-".code) && !Punctuation.is("a".code));
		});
		test("a block container's children are all block-level or all inline-level", () -> property(MARKUP, html -> {
			var t = build(html);
			function walk(b:Box) {
				var kids = b.children();
				if (b.container && kids.length > 0) {
					var blocks = kids.filter(k -> k.blockLevel).length;
					assert(blocks == 0 || blocks == kids.length, '$b: ${kids.length} children, $blocks blocks');
				}
				for (k in kids) walk(k);
			}
			walk(t.root);
		}, {cases: 200}));
		test("made in part, then the rest: the tree made at once", () -> property(MARKUP, html -> {
			function made(budget:Int):String {
				var doc = Dom.parse('<!doctype html><body>$html<div>$html</div>$html');
				var t = BoxTree.build(doc, CssCascade.styles(doc), {contexts: helder.engine.ui.flow.Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s), budget: budget});
				t.finish();
				return t.dump();
			}
			equals(made(1), made(-1));
		}, {cases: 200}));
		test("made in part: counters and ::after go on where the making stopped", () -> {
			var body = '<style>body { counter-reset: n } p { counter-increment: n } p::before { content: counter(n) } div::after { content: "end" }</style>'
				+ '<div>' + [for (_ in 0...30) '<p>x</p>'].join("") + '</div>';
			var doc = Dom.parse('<!doctype html><body>$body');
			var t = BoxTree.build(doc, CssCascade.styles(doc), {contexts: helder.engine.ui.flow.Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s), budget: 10});
			equals(t.partial, true);
			t.finish();
			equals(t.partial, false);
			equals(t.dump(), tree(body) + "\n");
		});
		test("the text runs are the document's text, in order", () -> property(MARKUP, html -> {
			var doc = Dom.parse('<!doctype html><body>$html');
			var t = BoxTree.build(doc, CssCascade.styles(doc), {contexts: helder.engine.ui.flow.Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s)});
			var text = new StringBuf();
			function walk(b:Box) {
				if (b.kind == Text && b.pseudo == null) text.add(b.text);
				for (c in b.children()) walk(c);
			}
			walk(t.root);
			// (white space alone between blocks is dropped)
			equals(squash(text.toString()), squash(shown(doc.body)));
		}, {cases: 200}));
	});
}

// (the text of what is displayed: display: none's left out)
private function shown(n:helder.engine.dom.Node):String {
	if (n.nodeType == helder.engine.dom.Node.TEXT_NODE) return (cast n : helder.engine.dom.Text).data;
	if (n.nodeType == helder.engine.dom.Node.ELEMENT_NODE && ((cast n : helder.engine.dom.Element).getAttribute("style") ?? "").indexOf("none") >= 0) return "";
	var out = "", c = n.firstChild;
	while (c != null) {
		out += shown(c);
		c = c.nextSibling;
	}
	return out;
}

private function squash(s:String):String
	return ~/\s+/g.replace(s, "");

private function build(body:String, ?image:String->Null<helder.core.Bitmap>):BoxTree {
	var doc = Dom.parse('<!doctype html><body>$body');
	return BoxTree.build(doc, CssCascade.styles(doc), {contexts: helder.engine.ui.flow.Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s), image: image});
}

private function tree(body:String):String
	return StringTools.trim(build(body).dump());

// (nested blocks, inlines, inline blocks, text and white space)
private final MARKUP:Gen<String> = c -> {
	function node(depth:Int):String {
		var kind = c.draw(int(0, depth > 3 ? 1 : 5));
		return switch kind {
			case 0: c.draw(pick(["a", "b c", " ", "\n  ", "x "]));
			case 1: "<br>";
			case _:
				var tag = c.draw(pick(["div", "span", "p", "b", "em"]));
				var style = c.draw(pick(["", " style=\"display:inline-block\"", " style=\"display:block\"", " style=\"display:contents\"", " style=\"display:none\""]));
				var n = c.draw(int(0, 3));
				'<$tag$style>' + [for (_ in 0...n) node(depth + 1)].join("") + '</$tag>';
		}
	}
	[for (_ in 0...c.draw(int(1, 4))) node(0)].join("");
};
