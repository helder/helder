package helder.engine.dom;

typedef MouseEventInit = UIEvent.UIEventInit & {
	var ?screenX:Float;
	var ?screenY:Float;
	var ?clientX:Float;
	var ?clientY:Float;
	var ?button:Int;
	var ?buttons:Int;
	var ?ctrlKey:Bool;
	var ?shiftKey:Bool;
	var ?altKey:Bool;
	var ?metaKey:Bool;
	var ?relatedTarget:EventTarget;
}

// UI Events' MouseEvent: where (in the viewport, clientX and clientY),
// which button, the modifiers held
class MouseEvent extends UIEvent {
	public var screenX(default, null):Float;
	public var screenY(default, null):Float;
	public var clientX(default, null):Float;
	public var clientY(default, null):Float;
	public var x(get, never):Float;
	public var y(get, never):Float;
	public var button(default, null):Int;
	public var buttons(default, null):Int;
	public var ctrlKey(default, null):Bool;
	public var shiftKey(default, null):Bool;
	public var altKey(default, null):Bool;
	public var metaKey(default, null):Bool;
	public var relatedTarget(default, null):Null<EventTarget>;

	public function new(type:String, ?init:MouseEventInit) {
		super(type, init);
		screenX = init?.screenX ?? 0;
		screenY = init?.screenY ?? 0;
		clientX = init?.clientX ?? 0;
		clientY = init?.clientY ?? 0;
		button = init?.button ?? 0;
		buttons = init?.buttons ?? 0;
		ctrlKey = init?.ctrlKey ?? false;
		shiftKey = init?.shiftKey ?? false;
		altKey = init?.altKey ?? false;
		metaKey = init?.metaKey ?? false;
		relatedTarget = init?.relatedTarget;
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
