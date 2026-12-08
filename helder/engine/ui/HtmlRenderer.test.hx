package helder.engine.ui;

import helder.engine.dom.Document;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Test;
import helder.view.Render;
import helder.core.graph.Graph.*;

function tests() {
	test("elements, attributes, text and styles", () -> {
		var doc = Dom.parse("<!doctype html><body>");
		var dispose = Render.render(HtmlFixture.card("Hi"), doc.body);
		equals(doc.body.innerHTML, '<div class="card" style="padding:8px"><h1 hidden="">Hi</h1><p>text</p></div>');
		dispose();
		equals(doc.body.innerHTML, "");
	});
	test("a signal bound", () -> {
		var doc = Dom.parse("<!doctype html><body>");
		var count = signal(0);
		Render.render(HtmlFixture.counter(count), doc.body);
		equals(doc.body.textContent, "count 0");
		count(5);
		flush();
		equals(doc.body.textContent, "count 5");
	});
	test("listeners", () -> {
		var doc = Dom.parse("<!doctype html><body>");
		var count = signal(0);
		Render.render(HtmlFixture.button(count), doc.body);
		var b:Element = cast doc.body.firstElementChild;
		b.dispatchEvent(new helder.engine.dom.Event("click"));
		b.dispatchEvent(new helder.engine.dom.Event("click"));
		flush();
		equals(b.textContent, "2");
	});
	test("controlled input value, textarea value, checkbox checked, and option value attribute", () -> {
		var doc = Dom.parse("<!doctype html><body>");
		var text = signal("hello");
		var body = signal("note");
		var on = signal(false);
		Render.render(HtmlFixture.controls(text, body, on), doc.body);
		var root:Element = cast doc.body.firstElementChild;
		var input:helder.engine.dom.HTMLInputElement = cast root.children.item(0);
		var area:helder.engine.dom.HTMLTextAreaElement = cast root.children.item(1);
		var box:helder.engine.dom.HTMLInputElement = cast root.children.item(2);
		var opt:Element = cast root.children.item(3);
		equals([input.value, area.value, Std.string(box.checked), opt.getAttribute("value")], ["hello", "note", "false", "a"]);

		// user edits dirty the value/checkedness; subsequent signal updates still apply
		input.setUserValue("typed");
		input.setSelectionRange(2, 2);
		text("typed");
		flush();
		equals([input.value, Std.string(input.selectionStart), Std.string(input.selectionEnd)], ["typed", "2", "2"]);

		text("reset");
		area.setUserValue("draft");
		body("updated");
		box.checked = true;
		on(true);
		flush();
		on(false);
		flush();
		equals([input.value, area.value, Std.string(box.checked)], ["reset", "updated", "false"]);
	});
}

class HtmlFixture implements helder.view.Markup {
	public static function card(title:String)
		return <div className="card" style={{padding: 8}}><h1 hidden>{title}</h1><p>text</p></div>;

	public static function counter(count:helder.core.graph.Signal<Int>)
		return <span>count {count}</span>;

	public static function button(count:helder.core.graph.Signal<Int>)
		return <button onClick={() -> count(c -> c + 1)}>{count}</button>;

	public static function controls(text:helder.core.graph.Signal<String>, body:helder.core.graph.Signal<String>, on:helder.core.graph.Signal<Bool>)
		return <div>
			<input type="text" value={text} />
			<textarea value={body} />
			<input type="checkbox" checked={on} />
			<option value="a">A</option>
		</div>;
}
