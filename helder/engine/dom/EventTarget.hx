package helder.engine.dom;

typedef AddEventListenerOptions = {
	var ?capture:Bool;
	var ?once:Bool;
	var ?passive:Bool;
	var ?signal:AbortSignal;
}

// addEventListener's options: an object, or capture alone
abstract ListenerOptions(AddEventListenerOptions) from AddEventListenerOptions to AddEventListenerOptions {
	@:from static function ofCapture(capture:Bool):ListenerOptions
		return {capture: capture};
}

@:allow(helder.engine.dom)
private class Listener {
	public final type:String;
	public final callback:Event->Void;
	// (what removeEventListener compares: the callback, or a script's function)
	public final key:Dynamic;
	public final capture:Bool;
	public final once:Bool;
	public final passive:Bool;
	public var removed = false;

	public function new(type, callback, key, capture, once, passive) {
		this.type = type;
		this.callback = callback;
		this.key = key;
		this.capture = capture;
		this.once = once;
		this.passive = passive;
	}
}

// (a step of an event's path: the target listened on, and the event's
// target there; null where it is not the target)
@:allow(helder.engine.dom)
@:noCompletion class PathItem {
	public final at:EventTarget;
	public final target:Null<EventTarget>;

	public function new(at, target) {
		this.at = at;
		this.target = target;
	}
}

// The DOM's EventTarget (dom.spec.whatwg.org, 2.7, 2.9): listeners, and
// dispatch along the path from the target up through its parents.
@:allow(helder.engine.dom)
class EventTarget {
	// (what few targets have, in a record made when first set: their listeners, a script's object for them
	// (helder.js's bindings), a node's mutation observers (Node.registered) and live lists (Node.views);
	// one field a node for the four)
	var rare:Null<TargetRare> = null;
	var listeners(get, set):Null<Array<Listener>>;
	@:noCompletion public var script(get, set):Null<Any>;

	inline function get_listeners():Null<Array<Listener>>
		return rare == null ? null : rare.listeners;

	function set_listeners(v:Null<Array<Listener>>):Null<Array<Listener>> {
		if (v != null || rare != null) (rare ??= new TargetRare()).listeners = v;
		return v;
	}

	inline function get_script():Null<Any>
		return rare == null ? null : rare.script;

	function set_script(v:Null<Any>):Null<Any> {
		if (v != null || rare != null) (rare ??= new TargetRare()).script = v;
		return v;
	}

	// what an exception a listener throws is reported to (the window's error event, where a script runs)
	@:noCompletion public static var report:Dynamic->Void = e -> haxe.Log.trace('Uncaught exception in a listener: $e', null);

	// (the wheel listeners that may cancel a scroll, not passive, everywhere:
	// a window's compositor leaves the wheel to the program while there are any)
	@:noCompletion public static var wheels = 0;

	public function new() {}

	public function addEventListener(type:String, callback:Null<Event->Void>, ?options:ListenerOptions)
		if (callback != null) listen(type, callback, callback, options);

	public function removeEventListener(type:String, callback:Null<Event->Void>, ?options:ListenerOptions)
		if (callback != null) unlisten(type, callback, options);

	// (a listener by its key: a script's function, which its callback calls)
	@:noCompletion public function listen(type:String, callback:Event->Void, key:Dynamic, ?options:ListenerOptions) {
		var o:AddEventListenerOptions = options ?? {};
		var signal = o.signal;
		if (signal != null && signal.aborted) return;
		var capture = o.capture == true;
		var list = listeners ?? (listeners = []);
		for (l in list)
			if (l.type == type && l.capture == capture && same(l.key, key)) return;
		var l = new Listener(type, callback, key, capture, o.once == true, o.passive == true);
		list.push(l);
		if (type == "wheel" && !l.passive) wheels++;
		if (signal != null) signal.algorithms.push(() -> drop(l));
	}

	@:noCompletion public function unlisten(type:String, key:Dynamic, ?options:ListenerOptions) {
		if (listeners == null) return;
		var o:AddEventListenerOptions = options ?? {};
		var capture = o.capture == true;
		for (l in listeners)
			if (l.type == type && l.capture == capture && same(l.key, key)) {
				drop(l);
				return;
			}
	}

	static function same(a:Dynamic, b:Dynamic):Bool
		return a == b || Reflect.isFunction(a) && Reflect.compareMethods(a, b);

	function drop(l:Listener) {
		if (!l.removed && l.type == "wheel" && !l.passive) wheels--;
		l.removed = true;
		if (listeners != null) listeners.remove(l);
	}

	// the event's default not prevented
	public function dispatchEvent(event:Event):Bool {
		if (event.dispatching || !event.initialized) throw new DOMException("The event is already being dispatched or not initialized", "InvalidStateError");
		event.isTrusted = false;
		return dispatch(event);
	}

	// (the parent in the event's path: a node's parent, a document's window)
	function parentTarget(event:Event):Null<EventTarget>
		return null;

	// (what a click on this target does, after its listeners: activation behaviour)
	function activate(event:Event):Bool
		return false;

	function dispatch(event:Event):Bool {
		event.dispatching = true;
		var path = event.path = [new PathItem(this, this)];
		var activation = event.type == "click" && Std.isOfType(event, MouseEvent) && hasActivation() ? this : null;
		var t = parentTarget(event);
		while (t != null) {
			if (activation == null && event.type == "click" && event.bubbles && Std.isOfType(event, MouseEvent) && t.hasActivation()) activation = t;
			path.push(new PathItem(t, null));
			t = t.parentTarget(event);
		}
		// (a checkbox toggled before its listeners see the click: legacy-pre-activation behaviour)
		if (activation != null) activation.preActivate(event);
		var i = path.length;
		while (--i >= 0) {
			var p = path[i];
			event.eventPhase = p.target != null ? Event.AT_TARGET : Event.CAPTURING_PHASE;
			invoke(p, event, true);
		}
		for (p in path) {
			if (p.target != null) event.eventPhase = Event.AT_TARGET;
			else {
				if (!event.bubbles) continue;
				event.eventPhase = Event.BUBBLING_PHASE;
			}
			invoke(p, event, false);
		}
		event.eventPhase = Event.NONE;
		event.currentTarget = null;
		event.path = [];
		event.dispatching = false;
		event.stopped = false;
		event.stoppedNow = false;
		if (activation != null) if (event.canceled) activation.cancelActivate(event) else activation.activate(event);
		return !event.canceled;
	}

	function hasActivation():Bool
		return false;

	function preActivate(event:Event) {}

	function cancelActivate(event:Event) {}

	static function invoke(p:PathItem, event:Event, capture:Bool) {
		event.target = event.path[0].target;
		if (event.stopped) return;
		var at = p.at;
		event.currentTarget = at;
		if (at.listeners == null) return;
		for (l in at.listeners.copy()) {
			if (l.removed || l.type != event.type || l.capture != capture) continue;
			if (l.once) at.drop(l);
			event.passive = l.passive;
			try l.callback(event) catch (e:Dynamic) report(e);
			event.passive = false;
			if (event.stoppedNow) break;
		}
	}
}

// (an event target's rare fields: EventTarget.rare)
@:noCompletion class TargetRare {
	public var listeners:Null<Array<Listener>> = null;
	public var script:Null<Any> = null;
	public var registered:Null<Array<Dynamic>> = null;
	// (a node's live lists: Node.views)
	public var views:Null<Views> = null;

	public function new() {}
}
