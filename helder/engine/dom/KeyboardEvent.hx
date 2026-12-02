package helder.engine.dom;

typedef KeyboardEventInit = UIEvent.UIEventInit & {
	var ?key:String;
	var ?code:String;
	var ?location:Int;
	var ?repeat:Bool;
	var ?isComposing:Bool;
	var ?ctrlKey:Bool;
	var ?shiftKey:Bool;
	var ?altKey:Bool;
	var ?metaKey:Bool;
}

// UI Events' KeyboardEvent: key is the key's value ("a", "Enter",
// "ArrowLeft"), code the physical key's
class KeyboardEvent extends UIEvent {
	public static inline var DOM_KEY_LOCATION_STANDARD = 0;
	public static inline var DOM_KEY_LOCATION_LEFT = 1;
	public static inline var DOM_KEY_LOCATION_RIGHT = 2;
	public static inline var DOM_KEY_LOCATION_NUMPAD = 3;

	public var key(default, null):String;
	public var code(default, null):String;
	public var location(default, null):Int;
	public var repeat(default, null):Bool;
	public var isComposing(default, null):Bool;
	public var ctrlKey(default, null):Bool;
	public var shiftKey(default, null):Bool;
	public var altKey(default, null):Bool;
	public var metaKey(default, null):Bool;

	public function new(type:String, ?init:KeyboardEventInit) {
		super(type, init);
		key = init?.key ?? "";
		code = init?.code ?? "";
		location = init?.location ?? DOM_KEY_LOCATION_STANDARD;
		repeat = init?.repeat ?? false;
		isComposing = init?.isComposing ?? false;
		ctrlKey = init?.ctrlKey ?? false;
		shiftKey = init?.shiftKey ?? false;
		altKey = init?.altKey ?? false;
		metaKey = init?.metaKey ?? false;
	}

	public function getModifierState(key:String):Bool
		return switch key {
			case "Control": ctrlKey;
			case "Shift": shiftKey;
			case "Alt": altKey;
			case "Meta": metaKey;
			case _: false;
		}
}
