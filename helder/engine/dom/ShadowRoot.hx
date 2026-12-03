package helder.engine.dom;

typedef ShadowRootInit = {
	var mode:String;
	var ?delegatesFocus:Bool;
	var ?slotAssignment:String;
	var ?clonable:Bool;
	var ?serializable:Bool;
}

// The DOM's ShadowRoot (4.8): a tree of its own an element hosts, its
// slots given the host's children (Slots); an event in it reaches the host
// retargeted (EventTarget's dispatch), a composed one past it.
@:allow(helder.engine.dom)
class ShadowRoot extends DocumentFragment {
	public var mode(default, null):String;
	public var delegatesFocus(default, null):Bool;
	public var slotAssignment(default, null):String;
	public var clonable(default, null):Bool;
	public var serializable(default, null):Bool;
	public var innerHTML(get, set):String;

	// (the parser's: made by a <template shadowrootmode>, replaced by an attachShadow of its mode)
	var declarative = false;
	var availableToElementInternals = false;

	function new(host:Element, init:ShadowRootInit) {
		super(host.doc);
		this.host = host;
		isShadow = true;
		mode = init.mode;
		delegatesFocus = init.delegatesFocus == true;
		slotAssignment = init.slotAssignment ?? "named";
		clonable = init.clonable == true;
		serializable = init.serializable == true;
	}

	// (the host, unless the event is not composed and started in this tree)
	override function parentTarget(event:Event):Null<EventTarget> {
		if (!event.composed && event.path.length > 0) {
			var first = event.path[0].at;
			if (Std.isOfType(first, Node) && (cast first : Node).root() == this) return null;
		}
		return host;
	}

	override function cloneOne(document:Document):Node
		throw new DOMException("A shadow root can't be cloned", "NotSupportedError");

	function get_innerHTML():String
		return Serializer.children(this);

	function set_innerHTML(v:String):String {
		Node.replaceAll(TreeBuilder.fragment(v, host, null), this);
		return v;
	}
}
