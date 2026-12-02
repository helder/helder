package helder.engine.ui;

import helder.engine.dom.Document;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.tools.test.Test;
import helder.app.view.Render;
import helder.app.view.graph.Graph.*;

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
}

class HtmlFixture implements helder.app.view.Markup {
	public static function card(title:String)
		return <div className="card" style={{padding: 8}}><h1 hidden>{title}</h1><p>text</p></div>;

	public static function counter(count:helder.app.view.graph.Signal<Int>)
		return <span>count {count}</span>;

	public static function button(count:helder.app.view.graph.Signal<Int>)
		return <button onClick={() -> count(c -> c + 1)}>{count}</button>;
}
