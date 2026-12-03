package helder.engine.dom;

typedef MouseEventInit = UIEvent.UIEventInit & {
	var ?screenX:Float;
	var ?screenY:Float;
	var ?clientX:Float;
	var ?clientY:Float;
	var ?movementX:Float;
	var ?movementY:Float;
	var ?button:Int;
	var ?buttons:Int;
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
	var ?relatedTarget:EventTarget;
}

// UI Events' MouseEvent: where (in the viewport, clientX and clientY),
// which button, the modifiers held
class MouseEvent extends UIEvent {
	public var screenX(default, null):Float;
	public var screenY(default, null):Float;
	public var clientX(default, null):Float;
	public var clientY(default, null):Float;
	public var movementX(default, null):Float;
	public var movementY(default, null):Float;
	public var x(get, never):Float;
	public var y(get, never):Float;
	public var button(default, null):Int;
	public var buttons(default, null):Int;
	public var ctrlKey(default, null):Bool;
	public var shiftKey(default, null):Bool;
	public var altKey(default, null):Bool;
	public var metaKey(default, null):Bool;
	public var relatedTarget(default, null):Null<EventTarget>;
	var extraModifiers:Int = 0;

	public function new(type:String, ?init:MouseEventInit) {
		super(type, init);
		screenX = init?.screenX ?? 0;
		screenY = init?.screenY ?? 0;
		clientX = init?.clientX ?? 0;
		clientY = init?.clientY ?? 0;
		movementX = init?.movementX ?? 0;
		movementY = init?.movementY ?? 0;
		button = init?.button ?? 0;
		buttons = init?.buttons ?? 0;
		ctrlKey = init?.ctrlKey ?? false;
		shiftKey = init?.shiftKey ?? false;
		altKey = init?.altKey ?? false;
		metaKey = init?.metaKey ?? false;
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
		relatedTarget = init?.relatedTarget;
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

	inline function get_x():Float
		return clientX;

	inline function get_y():Float
		return clientY;

	override function getRelated():Null<EventTarget>
		return relatedTarget;

	override function setRelated(t:Null<EventTarget>)
		relatedTarget = t;
}
