package helder.engine.dom;

typedef PointerEventInit = MouseEvent.MouseEventInit & {
	var ?pointerId:Int;
	var ?width:Float;
	var ?height:Float;
	var ?pressure:Float;
	var ?pointerType:String;
	var ?isPrimary:Bool;
}

// Pointer Events' PointerEvent (w3c.github.io/pointerevents): a mouse, a
// pen or a finger ("mouse", "pen", "touch")
class PointerEvent extends MouseEvent {
	public var pointerId(default, null):Int;
	public var width(default, null):Float;
	public var height(default, null):Float;
	public var pressure(default, null):Float;
	public var pointerType(default, null):String;
	public var isPrimary(default, null):Bool;

	public function new(type:String, ?init:PointerEventInit) {
		super(type, init);
		pointerId = init?.pointerId ?? 0;
		width = init?.width ?? 1;
		height = init?.height ?? 1;
		pressure = init?.pressure ?? 0;
		pointerType = init?.pointerType ?? "";
		isPrimary = init?.isPrimary ?? false;
	}
}
