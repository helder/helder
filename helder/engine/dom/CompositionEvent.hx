package helder.engine.dom;

typedef CompositionEventInit = UIEvent.UIEventInit & {
	var ?data:String;
}

// UI Events' CompositionEvent: an input method's compositionstart,
// compositionupdate and compositionend, their text
class CompositionEvent extends UIEvent {
	public var data(default, null):String;

	public function new(type:String, ?init:CompositionEventInit) {
		super(type, init);
		data = init?.data ?? "";
	}
}
