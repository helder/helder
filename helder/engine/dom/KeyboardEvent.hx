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
	var ?modifierAltGraph:Bool;
	var ?modifierCapsLock:Bool;
	var ?modifierFn:Bool;
	var ?modifierFnLock:Bool;
	var ?modifierHyper:Bool;
	var ?modifierNumLock:Bool;
	var ?modifierScrollLock:Bool;
	var ?modifierSuper:Bool;
	var ?modifierSymbol:Bool;
	var ?modifierSymbolLock:Bool;
	var ?charCode:Int;
	var ?keyCode:Int;
	var ?which:Int;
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
	public var charCode(default, null):Int;
	public var keyCode(default, null):Int;
	public var which(default, null):Int;
	var extraModifiers:Int = 0;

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
		charCode = init?.charCode ?? 0;
		keyCode = init?.keyCode ?? 0;
		which = init?.which ?? 0;
		if (init != null) {
			if (init.modifierAltGraph == true) extraModifiers |= 1 << 0;
			if (init.modifierCapsLock == true) extraModifiers |= 1 << 1;
			if (init.modifierFn == true) extraModifiers |= 1 << 2;
			if (init.modifierFnLock == true) extraModifiers |= 1 << 3;
			if (init.modifierHyper == true) extraModifiers |= 1 << 4;
			if (init.modifierNumLock == true) extraModifiers |= 1 << 5;
			if (init.modifierScrollLock == true) extraModifiers |= 1 << 6;
			if (init.modifierSuper == true) extraModifiers |= 1 << 7;
			if (init.modifierSymbol == true) extraModifiers |= 1 << 8;
			if (init.modifierSymbolLock == true) extraModifiers |= 1 << 9;
		}
	}

	public function initKeyboardEvent(type:String, bubbles = false, cancelable = false, ?view:Window, key = "", location = 0, ctrlKey = false, altKey = false,
			shiftKey = false, metaKey = false) {
		if (dispatching) return;
		initUIEvent(type, bubbles, cancelable, view, 0);
		this.key = key;
		this.location = location;
		this.ctrlKey = ctrlKey;
		this.altKey = altKey;
		this.shiftKey = shiftKey;
		this.metaKey = metaKey;
	}

	public function getModifierState(key:String):Bool
		return switch key {
			case "Control": ctrlKey;
			case "Shift": shiftKey;
			case "Alt": altKey;
			case "Meta": metaKey;
			case "AltGraph": (extraModifiers & (1 << 0)) != 0;
			case "CapsLock": (extraModifiers & (1 << 1)) != 0;
			case "Fn": (extraModifiers & (1 << 2)) != 0;
			case "FnLock": (extraModifiers & (1 << 3)) != 0;
			case "Hyper": (extraModifiers & (1 << 4)) != 0;
			case "NumLock": (extraModifiers & (1 << 5)) != 0;
			case "ScrollLock": (extraModifiers & (1 << 6)) != 0;
			case "Super": (extraModifiers & (1 << 7)) != 0;
			case "Symbol": (extraModifiers & (1 << 8)) != 0;
			case "SymbolLock": (extraModifiers & (1 << 9)) != 0;
			case _: false;
		}
}
