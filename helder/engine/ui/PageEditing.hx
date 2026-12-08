package helder.engine.ui;

import helder.engine.dom.Document;
import helder.engine.dom.Element;

// What a Page has no part in itself, set by a program that shows any page
// (helder.web.host.Editable): the selection's text as it is rendered, and
// the edits of what is contenteditable.
interface PageEditing {
	function selectedText(doc:Document):String;
	// el is contenteditable (null: nothing edited)
	function host(el:Null<Element>):Null<Element>;
	// its selection replaced (its beforeinput fired already where asked is true)
	function insert(host:Element, text:String, inputType:String, asked:Bool):Void;
	function cut(host:Element):Void;
}
