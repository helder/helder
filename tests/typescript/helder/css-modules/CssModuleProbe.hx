import helder.engine.css.CssCascade;
import helder.engine.css.CssModule;
import helder.engine.dom.Dom;

class CssModuleProbe {
	// markup rendered into a document's body: its HTML
	@:typescript public static function html(v:helder.engine.ui.HtmlView):String {
		var doc = new helder.engine.dom.Document().implementation.createHTMLDocument();
		helder.app.view.Render.render(v, doc.body);
		return doc.body.innerHTML;
	}

	@:typescript public static function measure(html:String):String {
		var doc = Dom.parse(html);
		var div = doc.getElementsByTagName("div").item(0);
		var style = CssCascade.themed(doc, []).computed(div);
		return [style.text("width"), style.text("font-weight"), Std.string(CssModule.sheets().length)].join(" ");
	}
}
