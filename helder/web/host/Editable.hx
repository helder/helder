package helder.web.host;

#if helder.eval
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.js.dom.Editing;
import helder.js.dom.RenderedText;

// A page's selection and contenteditable elements, as its keys, its typed
// text and its clipboard read and edit them (Page.editor)
class Editable implements helder.engine.ui.PageEditing {
	function new() {}

	public static function use() {
		helder.engine.ui.Page.editor = new Editable();
		Editing.typedByKeys = false;
	}

	public function selectedText(doc:Document):String {
		var s = doc.getSelection();
		return s.rangeCount == 0 ? "" : RenderedText.ofRange(s.getRangeAt(0));
	}

	public function host(el:Null<Element>):Null<Element>
		return Editing.editingHostOf(el);

	public function insert(host:Element, text:String, inputType:String, asked:Bool)
		Editing.edit(host, inputType, text, "inserttext", text, asked);

	public function cut(host:Element)
		Editing.edit(host, "deleteByCut", null, "delete", "");
}
#end
