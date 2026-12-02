package markup;

import helder.tools.test.Test;
import helder.app.view.Render;
import markup.Widgets;

function Badge():helder.app.view.View
	return <b>new</b>;

function html(v:helder.app.view.View):String {
	var d = new helder.engine.dom.Document().implementation.createHTMLDocument();
	Render.render(v, d.body);
	return d.body.innerHTML;
}

function tests() {
	test("markup in module-level functions, without implements Markup", () -> {
		equals(html(Widgets.Panel({title: "hello"})), '<div class="panel"><span class="label">hello</span><span>plain</span></div>');
		equals(html(Badge()), "<b>new</b>");
	});
}
