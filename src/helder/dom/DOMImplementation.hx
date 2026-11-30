package helder.dom;

// The DOM's DOMImplementation (document.implementation): new documents
class DOMImplementation {
	public function new() {}

	// an HTML document of a doctype, html, head (its title, when given) and body
	public function createHTMLDocument(?title:String):Document {
		var d = @:privateAccess Document.html();
		d.appendChild(@:privateAccess new DocumentType(d, "html", "", ""));
		var html = d.createElement("html"), head = d.createElement("head");
		d.appendChild(html);
		html.appendChild(head);
		if (title != null) head.appendChild(d.createElement("title")).appendChild(d.createTextNode(title));
		html.appendChild(d.createElement("body"));
		return d;
	}
}
