package helder.engine.dom;

typedef InputEventInit = UIEvent.UIEventInit & {
	var ?data:String;
	var ?inputType:String;
	var ?isComposing:Bool;
}

// UI Events' InputEvent: beforeinput and input ("insertText", its data)
class InputEvent extends UIEvent {
	public var data(default, null):Null<String>;
	public var inputType(default, null):String;
	public var isComposing(default, null):Bool;

	public function new(type:String, ?init:InputEventInit) {
		super(type, init);
		data = init?.data;
		inputType = init?.inputType ?? "";
		isComposing = init?.isComposing ?? false;
	}
}
