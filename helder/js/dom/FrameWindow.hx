package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.TreeBuilder;
import helder.engine.dom.Window;
import helder.js.Values;

// An iframe's window: its browsing context, kept from the element's
// insertion to its removal, its document replaced as it navigates (Iframes).
class FrameWindow extends Window {
	public final element:Element;
	public final parent:Window;
	public var document(default, null):Document;
	// another origin than its parent's: its document out of reach, no script of its run here
	public var foreign = false;
	// (foreign: what it is, "null" for a sandbox's or a data URL's)
	public var origin = "null";
	public var closed = false;
	// (a sandbox without allow-scripts: false)
	public var scripted = true;
	// (the empty document it starts with, until another is shown: it loads nothing in its place)
	public var initial = true;
	// (its document's parser, from document.open() or write() until close())
	public var writer:Null<TreeBuilder> = null;
	// (moved by each navigation: an earlier document's timers and loads are dropped)
	public var epoch = 0;
	// (a load waiting for its task)
	public var pending = false;
	public var firing = false;
	public var loading:Null<() -> Void> = null;
	// (its scripts' own: FrameScripts.Scope)
	public var scope:Dynamic = null;
	// (what a window of another origin sees of it)
	public var remote:Dynamic = null;
	public var history:Dynamic = null;
	// (its customElements: CustomElements.Registry)
	public var registry:Dynamic = null;
	public final place:Locations.Place;
	public final location:Accessor;

	public function new(element:Element, parent:Window, document:Document) {
		super(document);
		this.element = element;
		this.parent = parent;
		this.document = document;
		place = new Locations.Place(document, element);
		location = Locations.ofFrame(place);
	}

	@:access(helder.engine.dom.Document)
	public function show(d:Document):Void {
		writer = null;
		document.defaultView = null;
		d.defaultView = this;
		document = place.doc = d;
	}
}
