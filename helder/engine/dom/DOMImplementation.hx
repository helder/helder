package helder.engine.dom;

// The DOM's DOMImplementation (document.implementation): new documents
@:allow(helder.engine.dom)
class DOMImplementation {
	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	public function new() {}

	public function createDocumentType(name:String, publicId:String, systemId:String):DocumentType {
		if (!Names.validDoctypeName(name)) throw new DOMException("invalid doctype name", "InvalidCharacterError");
		return new DocumentType(owner ?? new Document(), name, publicId, systemId);
	}

	// an XML document, its element when qualifiedName isn't empty
	public function createDocument(namespace:Null<String>, qualifiedName:String, ?doctype:DocumentType):Document {
		var d = new Document();
		var el = qualifiedName == "" ? null : d.createElementNS(namespace, qualifiedName);
		if (doctype != null) d.appendChild(doctype);
		if (el != null) d.appendChild(el);
		d.contentType = switch namespace {
			case Namespaces.HTML: "application/xhtml+xml";
			case Namespaces.SVG: "image/svg+xml";
			case _: "application/xml";
		}
		return d;
	}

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

	public function hasFeature():Bool
		return true;

	// (the document whose implementation this is: its doctypes' node document)
	var owner:Null<Document> = null;
}
