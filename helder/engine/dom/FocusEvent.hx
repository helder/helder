package helder.engine.dom;

typedef FocusEventInit = UIEvent.UIEventInit & {
	var ?relatedTarget:EventTarget;
}

// UI Events' FocusEvent: focus and blur (not bubbling), focusin and focusout
class FocusEvent extends UIEvent {
	public var relatedTarget(default, null):Null<EventTarget>;

	public function new(type:String, ?init:FocusEventInit) {
		super(type, init);
		relatedTarget = init?.relatedTarget;
	}

	override function getRelated():Null<EventTarget>
		return relatedTarget;

	override function setRelated(t:Null<EventTarget>)
		relatedTarget = t;
}
