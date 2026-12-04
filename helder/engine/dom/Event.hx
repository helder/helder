package helder.engine.dom;

typedef EventInit = {
	var ?bubbles:Bool;
	var ?cancelable:Bool;
	var ?composed:Bool;
}

// The DOM's Event (dom.spec.whatwg.org, 2.2).
@:allow(helder.engine.dom)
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
	public var cancelBubble(get, set):Bool;
	public var returnValue(get, set):Bool;

	// (a script's object for this event: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	var stopped = false;
	var stoppedNow = false;
	var canceled = false;
	var passive = false;
	var dispatching = false;
	var initialized = true;
	var inShadowTree = false;
	var path:Array<EventTarget.PathItem> = [];

	// (the clock for Event.timeStamp: hooked to performance.now() by the JS DOM)
	@:noCompletion public static var now:Void->Float = () -> haxe.Timer.stamp() * 1000;

	public function new(type:String, ?init:EventInit) {
		this.type = type;
		bubbles = init?.bubbles ?? false;
		cancelable = init?.cancelable ?? false;
		composed = init?.composed ?? false;
		timeStamp = now();
	}

	// (document.createEvent's: not initialized until initEvent)
	@:noCompletion public static function uninitialized(e:Event):Event {
		e.initialized = false;
		e.type = "";
		return e;
	}

	function get_defaultPrevented():Bool
		return canceled;

	function get_cancelBubble():Bool
		return stopped;

	function set_cancelBubble(v:Bool):Bool {
		if (v) stopped = true;
		return v;
	}

	function get_returnValue():Bool
		return !canceled;

	function set_returnValue(v:Bool):Bool {
		if (!v) preventDefault();
		return v;
	}

	// the path as the current target may see it: no closed shadow tree's targets but its own (DOM 2.2)
	public function composedPath():Array<EventTarget> {
		if (path.length == 0) return [];
		var current = currentTarget;
		var out:Array<EventTarget> = [current];
		var at = 0, hidden = 0, i = path.length - 1;
		while (i >= 0) {
			if (path[i].closedRoot) hidden++;
			if (path[i].at == current) {
				at = i;
				break;
			}
			if (path[i].closedSlot) hidden--;
			i--;
		}
		var level = hidden, max = hidden;
		i = at - 1;
		while (i >= 0) {
			if (path[i].closedRoot) level++;
			if (level <= max) out.unshift(path[i].at);
			if (path[i].closedSlot) {
				level--;
				if (level < max) max = level;
			}
			i--;
		}
		level = max = hidden;
		i = at + 1;
		while (i < path.length) {
			if (path[i].closedSlot) level++;
			if (level <= max) out.push(path[i].at);
			if (path[i].closedRoot) {
				level--;
				if (level < max) max = level;
			}
			i++;
		}
		return out;
	}

	// (a MouseEvent's or FocusEvent's relatedTarget, retargeted along the path)
	function getRelated():Null<EventTarget>
		return null;

	function setRelated(t:Null<EventTarget>) {}

	public function stopPropagation()
		stopped = true;

	public function stopImmediatePropagation() {
		stopped = true;
		stoppedNow = true;
	}

	public function preventDefault()
		if (cancelable && !passive) canceled = true;

	public function initEvent(type:String, bubbles = false, cancelable = false) {
		if (dispatching) return;
		initialized = true;
		stopped = false;
		stoppedNow = false;
		canceled = false;
		isTrusted = false;
		target = null;
		this.type = type;
		this.bubbles = bubbles;
		this.cancelable = cancelable;
	}
}
