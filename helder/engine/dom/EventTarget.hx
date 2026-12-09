package helder.engine.dom;

typedef AddEventListenerOptions = {
	var ?capture:Bool;
	var ?once:Bool;
	var ?passive:Bool;
	var ?signal:AbortSignal;
	// (an event handler attribute markup gave: before the others)
	@:noCompletion var ?first:Bool;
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
// target there (null where it is not the target), its related target
// there; a closed shadow root, a slot in a closed tree: composedPath hides)
@:allow(helder.engine.dom)
@:noCompletion class PathItem {
	public final at:EventTarget;
	public final target:Null<EventTarget>;
	public final related:Null<EventTarget>;
	public final closedRoot:Bool;
	public final closedSlot:Bool;
	public final inShadow:Bool;

	public function new(at, target, related = null, closedSlot = false, knownLight = false) {
		this.at = at;
		this.target = target;
		this.related = related;
		this.closedSlot = closedSlot;
		if (knownLight) {
			closedRoot = false;
			inShadow = false;
		} else {
			closedRoot = Std.isOfType(at, Node) && (cast at : Node).nodeType == Node.DOCUMENT_FRAGMENT_NODE
				&& (cast at : DocumentFragment).isShadow && (cast at : ShadowRoot).mode == "closed";
			inShadow = EventTarget.inShadow(at);
		}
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
		var passive = o.passive != null ? o.passive : defaultPassive(type);
		var l = new Listener(type, callback, key, capture, o.once == true, passive);
		if (o.first == true) list.unshift(l) else list.push(l);
		if (type == "wheel" && !l.passive) wheels++;
		if (signal != null) signal.algorithms.push(() -> drop(l));
	}

	// (DOM 2.7 default passive value: touch/wheel listeners on the window, document, documentElement or body)
	function defaultPassive(type:String):Bool {
		if (type != "touchstart" && type != "touchmove" && type != "wheel" && type != "mousewheel") return false;
		if (Std.isOfType(this, Window) || Std.isOfType(this, Document)) return true;
		if (Std.isOfType(this, Node)) {
			var n:Node = cast this, d = n.ownerDocument;
			return d != null && (n == d.documentElement || n == d.body);
		}
		return false;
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

	// (an element's on* attribute markup gave it, a body's for its window, made its listener at its first event:
	// helder.js's bindings)
	@:noCompletion public static var inlineHandler:Null<(EventTarget, String) -> Void> = null;

	// the DOM's dispatch (2.9): the path up through each parent (a slotted node's slot, a shadow root's host),
	// the target and related target retargeted at each step, a shadow tree's own left out of what its host's see
	function dispatch(event:Event):Bool {
		event.dispatching = true;
		var path = event.path = [];
		var target:EventTarget = this;
		var original = event.getRelated();
		var related = Node.retarget(original, target);
		var activation:Null<EventTarget> = null;
		var clear = false;
		if (target != related || target == original) {
			var click = event.type == "click" && Std.isOfType(event, MouseEvent);
			if (click && hasActivation()) activation = this;
			var isNodeTarget = Std.isOfType(target, Node);
			var root = isNodeTarget ? (cast target : Node).root() : null;
			var slottable = isNodeTarget && Node.shadows != null && (cast target : Node).assigned() ? target : null;
			var inLight = root != null && root.nodeType == Node.DOCUMENT_NODE && slottable == null;
			path.push(new PathItem(this, this, related, false, inLight));
			var closedSlot = false;
			var parent = parentTarget(event);
			while (parent != null) {
				if (inLight) {
					if (Std.isOfType(parent, Node)) {
						var pn:Node = cast parent;
						if (Node.shadows != null && pn.assigned()) {
							slottable = parent;
							inLight = false;
						}
					}
					if (inLight) {
						related = original == null ? null : Node.retarget(original, parent);
						if (click && event.bubbles && activation == null && parent.hasActivation()) activation = parent;
						path.push(new PathItem(parent, null, related, false, true));
						parent = parent.parentTarget(event);
						continue;
					}
				}
				if (slottable != null) {
					slottable = null;
					var r = (cast parent : Node).root();
					if (r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow && (cast r : ShadowRoot).mode == "closed")
						closedSlot = true;
				}
				if (Std.isOfType(parent, Node) && Node.shadows != null && (cast parent : Node).assigned()) slottable = parent;
				related = original == null ? null : Node.retarget(original, parent);
				if (!Std.isOfType(parent, Node) || root != null && Node.shadowIncludingAncestor(root, cast parent)) {
					if (click && event.bubbles && activation == null && parent.hasActivation()) activation = parent;
					path.push(new PathItem(parent, null, related, closedSlot));
				} else if (parent == related) {
					parent = null;
				} else {
					target = parent;
					root = (cast target : Node).root();
					if (click && activation == null && target.hasActivation()) activation = target;
					path.push(new PathItem(parent, target, related, closedSlot));
				}
				if (parent != null) parent = parent.parentTarget(event);
				closedSlot = false;
			}
			var i = path.length;
			while (--i >= 0) if (path[i].target != null) break;
			var last = path[i];
			clear = !inLight && (inShadow(last.target) || inShadow(last.related));
			// (a checkbox toggled before its listeners see the click: legacy-pre-activation behaviour)
			if (activation != null) activation.preActivate(event);
			var i = path.length;
			while (--i >= 0) {
				event.eventPhase = path[i].target != null ? Event.AT_TARGET : Event.CAPTURING_PHASE;
				invoke(i, event, true);
			}
			for (i in 0...path.length) {
				if (path[i].target != null) event.eventPhase = Event.AT_TARGET;
				else {
					if (!event.bubbles) continue;
					event.eventPhase = Event.BUBBLING_PHASE;
				}
				invoke(i, event, false);
			}
		} else {
			clear = true;
		}
		event.eventPhase = Event.NONE;
		event.currentTarget = null;
		event.inShadowTree = false;
		event.path = [];
		event.dispatching = false;
		event.stopped = false;
		event.stoppedNow = false;
		if (clear) {
			event.target = null;
			event.setRelated(null);
		}
		if (activation != null) if (event.canceled) activation.cancelActivate(event) else activation.activate(event);
		return !event.canceled;
	}

	// (a node in a shadow tree)
	static function inShadow(t:Null<EventTarget>):Bool {
		if (t == null || !Std.isOfType(t, Node)) return false;
		var r = (cast t : Node).root();
		return r.nodeType == Node.DOCUMENT_FRAGMENT_NODE && (cast r : DocumentFragment).isShadow;
	}

	function hasActivation():Bool
		return false;

	function preActivate(event:Event) {}

	function cancelActivate(event:Event) {}

	static function legacyType(type:String):Null<String>
		return switch type {
			case "animationend": "webkitAnimationEnd";
			case "animationiteration": "webkitAnimationIteration";
			case "animationstart": "webkitAnimationStart";
			case "transitionend": "webkitTransitionEnd";
			case _: null;
		}

	static function invoke(index:Int, event:Event, capture:Bool) {
		var p = event.path[index], i = index;
		while (event.path[i].target == null) i--;
		event.target = event.path[i].target;
		event.setRelated(p.related);
		if (event.stopped) return;
		var at = p.at;
		event.currentTarget = at;
		event.inShadowTree = p.inShadow;
		if (inlineHandler != null && !capture) inlineHandler(at, event.type);
		var listeners = at.listeners;
		if (listeners == null || listeners.length == 0) return;
		var origType = event.type;
		var matchType = origType;
		if (event.isTrusted) {
			var legacy = legacyType(origType);
			if (legacy != null) {
				var hasUnprefixed = false;
				for (l in listeners)
					if (!l.removed && l.type == origType) {
						hasUnprefixed = true;
						break;
					}
				if (!hasUnprefixed) matchType = legacy;
			}
		}
		var hasMatch = false;
		for (l in listeners)
			if (!l.removed && l.type == matchType && l.capture == capture) {
				hasMatch = true;
				break;
			}
		if (!hasMatch) return;
		var list = listeners.copy();
		if (matchType != origType) event.type = matchType;
		for (l in list) {
			if (l.removed || l.type != matchType || l.capture != capture) continue;
			if (l.once) at.drop(l);
			event.passive = l.passive;
			try l.callback(event) catch (e:Dynamic) report(e);
			event.passive = false;
			if (event.stoppedNow) break;
		}
		if (matchType != origType) event.type = origType;
	}
}

// (an event target's rare fields: EventTarget.rare)
@:noCompletion class TargetRare {
	public var listeners:Null<Array<Listener>> = null;
	public var script:Null<Any> = null;
	public var registered:Null<Array<Dynamic>> = null;
	// (a node's live lists: Node.views)
	public var views:Null<Views> = null;
	// (an element's shadow root; a slot's or slottable's assignment: Slots)
	public var shadow:Null<ShadowRoot> = null;
	public var slotting:Null<ShadowHooks.Slotting> = null;
	// (an element's content in place of its children: helder.engine.ui's ReplacedContent)
	public var content:Dynamic = null;
	// (a script element's: its script run, or never to be)
	public var started = false;
	// (an element's [[CryptographicNonce]] once its nonce attribute was hidden: Policies.hide)
	public var nonce:Null<String> = null;
	// (a meta element's Content Security Policy, read once; kept: in its document's list, not only seen by the checks of
	// what follows it: Policies)
	public var policy:Null<helder.web.csp.Policy> = null;
	public var policyRead = false;
	public var policyKept = false;
	// (a <style>'s or <link rel=stylesheet>'s CSP check: what it was for, and whether it blocked)
	public var sheet:Null<String> = null;
	public var sheetBlocked = false;
	// (a style attribute's CSP check: the value it was for, and whether it blocked; CSSOM's own writes not checked)
	public var attrStyle:Null<String> = null;
	public var attrStyleBlocked = false;
	// (a base element's base-uri check: the URL it was for, and whether it blocked)
	public var baseChecked:Null<String> = null;
	public var baseBlocked = false;

	// (its "force async" false: the parser's, or async set)
	public var ordered = false;

	public function new() {}
}
