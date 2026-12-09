package helder.engine.ui.box;

import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.Event as DomEvent;
import helder.tools.test.Test;
import helder.engine.ui.Key;
import helder.engine.ui.Page;

// A document in a window gets the window's input as the DOM's events
function tests() {
	function mount(html:String):{ui:Page, doc:helder.engine.dom.Document} {
		var doc = Dom.parse('<!doctype html><style>body { margin: 0; font: 10px/1 Ahem } div { height: 20px }</style>' + html);
		var f = new FontMatch();
		f.register(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf"), "Ahem");
		var ui = Page.html(200, 100, doc, {fonts: f});
		ui.update();
		return {ui: ui, doc: doc};
	}
	function log(doc:helder.engine.dom.Document, id:String, types:Array<String>, seen:Array<String>) {
		var el = doc.getElementById(id);
		for (t in types) el.addEventListener(t, (e:DomEvent) -> seen.push('$id ${e.type}${e.isTrusted ? "" : " untrusted"}'));
	}
	test("a press and release: pointer, mouse and click events", () -> {
		var m = mount("<div id=a></div><div id=b></div>"), seen = [];
		log(m.doc, "a", ["pointerdown", "mousedown", "pointerup", "mouseup", "click"], seen);
		m.ui.pointerMove(10, 5);
		m.ui.pointerDown(10, 5, 1);
		m.ui.pointerUp(10, 5, 1);
		equals(seen, ["a pointerdown", "a mousedown", "a pointerup", "a mouseup", "a click"]);
	});
	test("a click where the press and the release were both", () -> {
		var m = mount("<section id=s><div id=a></div><div id=b></div></section>"), seen = [];
		log(m.doc, "s", ["click"], seen);
		log(m.doc, "a", ["click"], seen);
		m.ui.pointerMove(10, 5);
		m.ui.pointerDown(10, 5, 1);
		m.ui.pointerMove(10, 25);
		m.ui.pointerUp(10, 25, 1);
		equals(seen, ["s click"]);
	});
	test("over, enter, out and leave as the pointer moves", () -> {
		var m = mount("<div id=a></div><div id=b></div>"), seen = [];
		log(m.doc, "a", ["pointerover", "pointerenter", "pointerout", "pointerleave"], seen);
		m.ui.pointerMove(10, 5);
		m.ui.pointerMove(10, 25);
		equals(seen, ["a pointerover", "a pointerenter", "a pointerout", "a pointerleave"]);
	});
	test("keys at the focused element, Tab's default prevented", () -> {
		var m = mount("<button id=a>a</button><button id=b>b</button>"), seen = [];
		log(m.doc, "a", ["keydown", "keyup", "focus", "blur"], seen);
		var a = m.doc.getElementById("a");
		a.addEventListener("keydown", e -> if ((cast e : helder.engine.dom.KeyboardEvent).key == "Tab") e.preventDefault());
		m.ui.pointerMove(5, 5);
		m.ui.pointerDown(5, 5, 1);
		m.ui.pointerUp(5, 5, 1);
		m.ui.keyDown(Key.TAB, 0);
		m.ui.keyUp(Key.TAB, 0);
		equals(seen, ["a focus", "a keydown", "a keyup"]);
	});
	test("middle button dispatches down, up, and auxclick without click", () -> {
		var m = mount("<div id=a></div><div id=b></div>"), seen = [];
		var a = m.doc.getElementById("a");
		for (t in ["pointerdown", "mousedown", "pointerup", "mouseup", "click", "auxclick"]) {
			a.addEventListener(t, (e:DomEvent) -> {
				var me:helder.engine.dom.MouseEvent = cast e;
				seen.push('${e.type}:${me.button}');
			});
		}
		m.ui.pointerMove(10, 5);
		m.ui.pointerDown(10, 5, 2);
		m.ui.pointerUp(10, 5, 2);
		equals(seen, ["pointerdown:1", "mousedown:1", "pointerup:1", "mouseup:1", "auxclick:1"]);
	});
	test("a key's code, keyCode and which, as pages test them (Google's sign-in: Enter by 13)", () -> {
		var m = mount("<div></div>"), seen = [];
		m.doc.addEventListener("keydown", e -> {
			var k:helder.engine.dom.KeyboardEvent = cast e;
			seen.push('${k.key} ${k.code} ${k.keyCode} ${k.which}');
		});
		for (k in [Key.ENTER, "a".code, "A".code, "7".code, Key.SPACE, Key.LEFT, ",".code, Key.F1, 0xE9]) m.ui.keyDown(k, 0);
		equals(seen, ["Enter Enter 13 13", "a KeyA 65 65", "A KeyA 65 65", "7 Digit7 55 55", "  Space 32 32", "ArrowLeft ArrowLeft 37 37",
			", Comma 188 188", "F1 F1 112 112", "\u00E9  0 0"]);
	});
}
