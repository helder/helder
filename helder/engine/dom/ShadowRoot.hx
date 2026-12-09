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
	// true for internal user-agent shadow roots (closed, never exposed to author JS / serialization / cloning)
	public var isUserAgent(default, null):Bool = false;
	// (a button's: a sheet for its host, whose children stay its own in the flat tree and inherit from it)
	public var bare = false;
	public var innerHTML(get, set):String;
	public var activeElement(get, never):Null<Element>;
	// Constructable stylesheets adopted by this shadow root (CssSheet or StyleSheetData)
	public var adoptedStyleSheets(default, set):Array<Dynamic> = [];

	// (the parser's: made by a <template shadowrootmode>, replaced by an attachShadow of its mode)
	var declarative = false;
	var availableToElementInternals = false;

	function new(host:Element, init:ShadowRootInit) {
		super(host.doc);
		this.host = host;
		isShadow = true;
		nodeFlags |= Node.FLAG_IN_SHADOW;
		mode = init.mode;
		delegatesFocus = init.delegatesFocus == true;
		slotAssignment = init.slotAssignment ?? "named";
		clonable = init.clonable == true;
		serializable = init.serializable == true;
	}

	function set_adoptedStyleSheets(v:Array<Dynamic>):Array<Dynamic> {
		adoptedStyleSheets = v ?? [];
		sheetsChanged();
		return adoptedStyleSheets;
	}

	// (a user-agent root's control: helder.engine.ui's ControlShadow)
	@:noCompletion public var control:Dynamic = null;

	// (its rules were read to style something: CssStyles)
	public var scoped = false;

	// its <style>s or adopted sheets changed
	public function sheetsChanged()
		if (scoped) doc.shadowChanged(host);

	// DocumentOrShadowRoot's activeElement: the focused element retargeted against this shadow root, or null if outside
	function get_activeElement():Null<Element> {
		var f = doc.focused;
		if (f == null || !f.isConnected) return null;
		var c:Null<EventTarget> = Node.retarget(f, this);
		if (c == null || !Std.isOfType(c, Node)) return null;
		var n:Node = cast c;
		return n.nodeType == Node.ELEMENT_NODE && n.root() == this ? cast n : null;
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

// Constructable stylesheet backing shared between DOM, CSS, and JS bindings
// without coupling helder.engine.dom to helder.engine.css.
class StyleSheetData {
	public static var globalVersion:Int = 0;

	public var cssText:String = "";
	public var version:Int = 0;
	public var disabled:Bool = false;
	public var media:String = "";
	public var ownerDocument:Null<Document> = null;
	// Cached parsed CssSheet (owned by helder.engine.css)
	public var parsed:Null<Dynamic> = null;
	public var parsedVersion:Int = -1;

	public function new(?ownerDocument:Document, ?media:String, disabled = false) {
		this.ownerDocument = ownerDocument;
		this.media = media ?? "";
		this.disabled = disabled;
	}

	public function replace(text:String) {
		cssText = text;
		version++;
		changed();
	}

	// (one no cascade has read styles nothing yet)
	function changed() {
		if (parsed == null) return;
		globalVersion++;
		if (ownerDocument != null) ownerDocument.bumpSheets();
	}

	public function setDisabled(v:Bool) {
		if (disabled == v) return;
		disabled = v;
		version++;
		changed();
	}
}
