package helder.dom;

typedef AddEventListenerOptions = {
	var ?capture:Bool;
	var ?once:Bool;
	var ?passive:Bool;
}

// addEventListener's options: an object, or capture alone
abstract ListenerOptions(AddEventListenerOptions) from AddEventListenerOptions to AddEventListenerOptions {
	@:from static function ofCapture(capture:Bool):ListenerOptions
		return {capture: capture};
}

private class Listener {
	public final type:String;
	public final callback:Event->Void;
	public final capture:Bool;
	public final once:Bool;
	public final passive:Bool;
	public var removed = false;

	public function new(type, callback, capture, once, passive) {
		this.type = type;
		this.callback = callback;
		this.capture = capture;
		this.once = once;
		this.passive = passive;
	}
}

// The DOM's EventTarget (dom.spec.whatwg.org, 2.7): listeners, and
// dispatch along the path from the target up through its parents.
@:allow(helder.dom)
class EventTarget {
	var listeners:Null<Array<Listener>> = null;

	public function new() {}

	public function addEventListener(type:String, callback:Null<Event->Void>, ?options:ListenerOptions) {
		if (callback == null) return;
		var o:AddEventListenerOptions = options ?? {};
		var capture = o.capture == true;
		var list = listeners ?? (listeners = []);
		for (l in list)
			if (l.type == type && l.capture == capture && Reflect.compareMethods(l.callback, callback)) return;
		list.push(new Listener(type, callback, capture, o.once == true, o.passive == true));
	}

	public function removeEventListener(type:String, callback:Null<Event->Void>, ?options:ListenerOptions) {
		if (callback == null || listeners == null) return;
		var o:AddEventListenerOptions = options ?? {};
		var capture = o.capture == true;
		for (l in listeners)
			if (l.type == type && l.capture == capture && Reflect.compareMethods(l.callback, callback)) {
				l.removed = true;
				listeners.remove(l);
				return;
			}
	}

	// the event's default not prevented
	public function dispatchEvent(event:Event):Bool {
		if (event.dispatching) throw new DOMException("The event is already being dispatched", "InvalidStateError");
		event.isTrusted = false;
		return dispatch(event);
	}

	// (the parent in the event's path: a node's parent, none past the document)
	function parentTarget():Null<EventTarget>
		return null;

	function dispatch(event:Event):Bool {
		event.dispatching = true;
		event.target = this;
		var path = event.path = [];
		var t:Null<EventTarget> = this;
		while (t != null) {
			path.push(t);
			t = t.parentTarget();
		}
		var i = path.length;
		while (--i >= 0 && !event.stopped) {
			event.eventPhase = i == 0 ? Event.AT_TARGET : Event.CAPTURING_PHASE;
			path[i].invoke(event, true);
		}
		for (k in 0...path.length) {
			if (event.stopped || k > 0 && !event.bubbles) break;
			event.eventPhase = k == 0 ? Event.AT_TARGET : Event.BUBBLING_PHASE;
			path[k].invoke(event, false);
		}
		event.eventPhase = Event.NONE;
		event.currentTarget = null;
		event.path = [];
		event.dispatching = false;
		event.stopped = false;
		event.stoppedNow = false;
		return !event.canceled;
	}

	function invoke(event:Event, capture:Bool) {
		if (listeners == null) return;
		event.currentTarget = this;
		for (l in listeners.copy()) {
			if (l.removed || l.type != event.type || l.capture != capture) continue;
			if (l.once) removeEventListener(l.type, l.callback, l.capture);
			event.passive = l.passive;
			try l.callback(event) catch (e:haxe.Exception) haxe.Log.trace('Uncaught exception in a ${event.type} listener: ${e.message}', null);
			event.passive = false;
			if (event.stoppedNow) break;
		}
	}
}
