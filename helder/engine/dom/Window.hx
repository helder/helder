package helder.engine.dom;

// The global object's EventTarget (HTML's Window): the last step of a
// document's events' path (its defaultView), where a script's errors are reported.
@:allow(helder.engine.dom)
class Window extends EventTarget {
	public function new(document:Document) {
		super();
		document.defaultView = this;
	}
}
