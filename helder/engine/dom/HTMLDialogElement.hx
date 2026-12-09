package helder.engine.dom;

// HTML's dialog element (4.11.4): shown (show), or modal in the top layer
// (showModal: the rest of the document inert, Escape cancels it), closed
// with a return value (close, requestClose); TopLayer does the work
@:allow(helder.engine.dom)
class HTMLDialogElement extends Element {
	public var open(get, set):Bool;
	public var returnValue = "";
	// (what had the focus when it opened)
	var previous:Null<Element> = null;

	function new(doc:Document, prefix:Null<String>) {
		super(doc, "dialog", Namespaces.HTML, prefix, Tags.DIALOG);
		// (its removing steps run: a modal one leaves the top layer)
		doc.selects++;
	}

	function get_open():Bool
		return hasAttribute("open");

	function set_open(v:Bool):Bool {
		if (v) setAttribute("open", "") else removeAttribute("open");
		return v;
	}

	public function show()
		TopLayer.show(this);

	public function showModal()
		TopLayer.showModal(this);

	public function close(?result:String)
		TopLayer.close(this, result);

	public function requestClose(?result:String)
		TopLayer.requestClose(this, result);
}
