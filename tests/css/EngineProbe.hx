import helder.engine.canvas.Canvas;
import helder.engine.css.CssTheme;
import helder.engine.css.CssUserAgentTheme;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.ui.box.DocumentView;

// The CSS engine as an app has it (the css lane): a tree built in code
// (helder.engine.dom), styled by sheets compiled at build time (HTML's; a
// todo list's look, engine-probe.css), laid out and painted by
// DocumentView on the CPU: no CSS, HTML or XML parser in its symbols. With
// -D css.parse, HTML's cascade (DocumentView.html) has them: the check's control.
class EngineProbe {
	static function main() {
		var doc = new Document();
		inline function el(tag:String, cls:String, ?text:String):Element {
			var e = doc.createElement(tag);
			e.setAttribute("class", cls);
			if (text != null) e.append(doc.createTextNode(text));
			return e;
		}
		var root = el("div", "app");
		doc.append(root);
		var title = el("h1", "title", "todos");
		root.append(title);
		var list = el("div", "list");
		var row = el("div", "row done");
		row.append(el("span", "check"), el("span", "label", "Task 1"));
		list.append(row);
		root.append(list);
		#if css.parse
		var view = DocumentView.html(doc, {userAgent: CssUserAgentTheme.sheet(), author: [CssTheme.file("engine-probe.css")]});
		#else
		var view = helder.engine.ui.box.DocumentApp.view(doc, [CssUserAgentTheme.sheet(), CssTheme.file("engine-probe.css")]);
		#end
		var canvas = new Canvas(480, 560);
		view.layout(480, 560);
		view.paint(canvas);
		var s = (cast view.styles : helder.engine.ui.box.CascadeStyles).css;
		Sys.println([view.root >= 0 ? "laid out" : "empty", s.computed(title).text("font-size"), s.computed(title).text("color"), s.computed(row).text("display"),
			s.computed(row).text("flex-direction"), s.computed(list).text("overflow-y")].join(" "));
	}
}
