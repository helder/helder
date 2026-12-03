package helder.engine.dom;

typedef PointerEventInit = MouseEvent.MouseEventInit & {
	var ?pointerId:Int;
	var ?width:Float;
	var ?height:Float;
	var ?pressure:Float;
	var ?tangentialPressure:Float;
	var ?tiltX:Int;
	var ?tiltY:Int;
	var ?twist:Int;
	var ?altitudeAngle:Float;
	var ?azimuthAngle:Float;
	var ?pointerType:String;
	var ?isPrimary:Bool;
	var ?persistentDeviceId:Int;
	var ?coalescedEvents:Array<PointerEvent>;
	var ?predictedEvents:Array<PointerEvent>;
}

// Pointer Events' PointerEvent (w3c.github.io/pointerevents): a mouse, a
// pen or a finger ("mouse", "pen", "touch")
class PointerEvent extends MouseEvent {
	public var pointerId(default, null):Int;
	public var width(default, null):Float;
	public var height(default, null):Float;
	public var pressure(default, null):Float;
	public var tangentialPressure(default, null):Float;
	public var tiltX(default, null):Int;
	public var tiltY(default, null):Int;
	public var twist(default, null):Int;
	public var altitudeAngle(default, null):Float;
	public var azimuthAngle(default, null):Float;
	public var pointerType(default, null):String;
	public var isPrimary(default, null):Bool;
	public var persistentDeviceId(default, null):Int;
	public var coalescedEvents(default, null):Array<PointerEvent>;
	public var predictedEvents(default, null):Array<PointerEvent>;

	public function new(type:String, ?init:PointerEventInit) {
		super(type, init);
		pointerId = init?.pointerId ?? 0;
		width = init?.width ?? 1;
		height = init?.height ?? 1;
		pressure = init?.pressure ?? 0;
		tangentialPressure = init?.tangentialPressure ?? 0;
		tiltX = init?.tiltX ?? 0;
		tiltY = init?.tiltY ?? 0;
		twist = init?.twist ?? 0;
		altitudeAngle = init?.altitudeAngle ?? (Math.PI / 2);
		azimuthAngle = init?.azimuthAngle ?? 0;
		pointerType = init?.pointerType ?? "";
		isPrimary = init?.isPrimary ?? false;
		persistentDeviceId = init?.persistentDeviceId ?? 0;
		coalescedEvents = init?.coalescedEvents ?? [];
		predictedEvents = init?.predictedEvents ?? [];
	}
}
