package helder.dom;

typedef EventInit = {
	var ?bubbles:Bool;
	var ?cancelable:Bool;
	var ?composed:Bool;
}

// The DOM's Event (dom.spec.whatwg.org, 2.2).
@:allow(helder.dom)
class Event {
	public static inline var NONE = 0;
	public static inline var CAPTURING_PHASE = 1;
	public static inline var AT_TARGET = 2;
	public static inline var BUBBLING_PHASE = 3;

	public var type(default, null):String;
	public var target(default, null):Null<EventTarget> = null;
	public var currentTarget(default, null):Null<EventTarget> = null;
	public var eventPhase(default, null) = NONE;
	public var bubbles(default, null):Bool;
	public var cancelable(default, null):Bool;
	public var composed(default, null):Bool;
	public var defaultPrevented(get, never):Bool;
	public var isTrusted(default, null) = false;
	public var timeStamp(default, null):Float;

	var stopped = false;
	var stoppedNow = false;
	var canceled = false;
	var passive = false;
	var dispatching = false;
	var path:Array<EventTarget> = [];

	public function new(type:String, ?init:EventInit) {
		this.type = type;
		bubbles = init?.bubbles ?? false;
		cancelable = init?.cancelable ?? false;
		composed = init?.composed ?? false;
		timeStamp = haxe.Timer.stamp() * 1000;
	}

	function get_defaultPrevented():Bool
		return canceled;

	public function composedPath():Array<EventTarget>
		return dispatching ? path.copy() : [];

	public function stopPropagation()
		stopped = true;

	public function stopImmediatePropagation() {
		stopped = true;
		stoppedNow = true;
	}

	public function preventDefault()
		if (cancelable && !passive) canceled = true;
}
