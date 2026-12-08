package helder.engine.dom;

typedef WheelEventInit = MouseEvent.MouseEventInit & {
	var ?deltaX:Float;
	var ?deltaY:Float;
	var ?deltaZ:Float;
	var ?deltaMode:Int;
}

// UI Events' WheelEvent
class WheelEvent extends MouseEvent {
	public static inline var DOM_DELTA_PIXEL = 0;
	public static inline var DOM_DELTA_LINE = 1;
	public static inline var DOM_DELTA_PAGE = 2;

	public var deltaX(default, null):Float;
	public var deltaY(default, null):Float;
	public var deltaZ(default, null):Float;
	public var deltaMode(default, null):Int;

	public function new(type:String, ?init:WheelEventInit) {
		super(type, init);
		deltaX = init?.deltaX ?? 0;
		deltaY = init?.deltaY ?? 0;
		deltaZ = init?.deltaZ ?? 0;
		deltaMode = init?.deltaMode ?? DOM_DELTA_PIXEL;
	}
}
