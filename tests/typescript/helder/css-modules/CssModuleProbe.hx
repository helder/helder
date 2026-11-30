import helder.css.CssCascade;
import helder.css.CssModule;
import helder.dom.Dom;

class CssModuleProbe {
	// markup rendered into a document's body: its HTML
	@:typescript public static function html(v:helder.ui.HtmlView):String {
		var doc = new helder.dom.Document().implementation.createHTMLDocument();
		helder.view.Render.render(v, doc.body);
		return doc.body.innerHTML;
	}

	@:typescript public static function measure(html:String):String {
		var doc = Dom.parse(html);
		var div = doc.getElementsByTagName("div").item(0);
		var style = CssCascade.themed(doc, []).computed(div);
		return [style.text("width"), style.text("font-weight"), Std.string(CssModule.sheets().length)].join(" ");
	}
}
