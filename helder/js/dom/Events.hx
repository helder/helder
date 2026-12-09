package helder.js.dom;

import helder.engine.dom.AbortController;
import helder.engine.dom.AbortSignal;
import helder.engine.dom.AnimationEvent;
import helder.engine.dom.CompositionEvent;
import helder.engine.dom.CustomEvent;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.Event.EventInit;
import helder.engine.dom.EventTarget;
import helder.engine.dom.EventTarget.ListenerOptions;
import helder.engine.dom.FocusEvent;
import helder.engine.dom.HtmlActivation.CommandEvent;
import helder.engine.dom.Element;
import helder.engine.dom.InputEvent;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.MouseEvent.MouseEventInit;
import helder.engine.dom.PointerEvent;
import helder.engine.dom.UIEvent;
import helder.engine.dom.UIEvent.UIEventInit;
import helder.engine.dom.WheelEvent;
import helder.engine.dom.Window;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (extra DOM/HTML event subclasses bound in Events.hx)
class DragEvent extends MouseEvent {
	public var dataTransfer(default, null):Dynamic;

	public function new(type:String, ?init:MouseEventInit, ?dataTransfer:Dynamic) {
		super(type, init);
		this.dataTransfer = dataTransfer;
	}
}

class TextEvent extends UIEvent {
	public var data:String = "";

	public function new(type:String, ?init:UIEventInit) {
		super(type, init);
	}
}

class TouchEvent extends UIEvent {
	public var altKey(default, null):Bool;
	public var metaKey(default, null):Bool;
	public var ctrlKey(default, null):Bool;
	public var shiftKey(default, null):Bool;

	public function new(type:String, ?init:UIEventInit, altKey = false, metaKey = false, ctrlKey = false, shiftKey = false) {
		super(type, init);
		this.altKey = altKey;
		this.metaKey = metaKey;
		this.ctrlKey = ctrlKey;
		this.shiftKey = shiftKey;
	}
}

class HashChangeEvent extends Event {
	public var oldURL(default, null):String;
	public var newURL(default, null):String;

	public function new(type:String, ?init:EventInit, oldURL = "", newURL = "") {
		super(type, init);
		this.oldURL = oldURL;
		this.newURL = newURL;
	}
}

class WebGLContextEvent extends Event {
	public final statusMessage:String;

	public function new(type:String, ?init:EventInit, statusMessage = "") {
		super(type, init);
		this.statusMessage = statusMessage;
	}
}

class BeforeUnloadEvent extends Event {
	public var beforeUnloadReturnValue:String = "";

	public function new(type:String, ?init:EventInit)
		super(type, init);
}

class PopStateEvent extends Event {
	public var state(default, null):Dynamic;

	public function new(type:String, ?init:EventInit, ?state:Dynamic) {
		super(type, init);
		this.state = state;
	}
}

class PageTransitionEvent extends Event {
	public var persisted(default, null):Bool;

	public function new(type:String, ?init:EventInit, persisted = false) {
		super(type, init);
		this.persisted = persisted;
	}
}

class StorageEvent extends Event {
	public var key(default, null):Null<String>;
	public var oldValue(default, null):Null<String>;
	public var newValue(default, null):Null<String>;
	public var url(default, null):String;
	public var storageArea(default, null):Dynamic;

	public function new(type:String, ?init:EventInit, ?key:String, ?oldValue:String, ?newValue:String, url = "", ?storageArea:Dynamic) {
		super(type, init);
		this.key = key;
		this.oldValue = oldValue;
		this.newValue = newValue;
		this.url = url;
		this.storageArea = storageArea;
	}
}

class DeviceMotionEvent extends Event {
	public function new(type:String, ?init:EventInit)
		super(type, init);
}

class DeviceOrientationEvent extends Event {
	public function new(type:String, ?init:EventInit)
		super(type, init);
}

class GamepadEvent extends Event {
	public var gamepad(default, null):Dynamic;

	public function new(type:String, ?init:EventInit, ?gamepad:Dynamic) {
		super(type, init);
		this.gamepad = gamepad;
	}
}

// EventTarget, Event and its kinds, AbortController and AbortSignal,
// DOMException as a script sees them (DOM 2–3, UI Events, Pointer Events)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.AbortSignal)
@:access(helder.engine.dom.CompositionEvent)
@:access(helder.js.Builtins)
class Events {
	static var perfTarget:Null<EventTarget> = null;

	static final OPT_FALSE:ListenerOptions = {capture: false};
	static final OPT_TRUE:ListenerOptions = {capture: true};

	static function target(t:Dynamic):EventTarget {
		if (Std.isOfType(t, JsDom)) {
			var x:Dynamic = (cast t : JsDom).target;
			if (Std.isOfType(x, EventTarget)) return cast x;
			return error("TypeError", "Illegal invocation");
		}
		if (same(t, undef())) {
			var cur = Dom.defaultTarget != null ? Dom.defaultTarget() : null;
			return cur ?? Dom.window;
		}
		if (t == Dom.global) return Dom.window;
		if (t != null && t == Builtins.globals.get("performance")) {
			if (perfTarget == null) {
				perfTarget = new EventTarget();
				perfTarget.script = t;
			}
			return perfTarget;
		}
		return error("TypeError", "Illegal invocation");
	}

	static inline function event(t:Dynamic):Event
		return self(t, Event);

	// (a listener: a function called with the current target as this, or an object's handleEvent)
	public static function callback(cb:Dynamic):Event->Void {
		if (isCallable(cb)) {
			return e -> {
				var v:Dynamic = e.script ?? wrap(e);
				var was = Dom.current;
				Dom.current = e.inShadowTree ? null : v;
				try {
					var ct = e.currentTarget;
					var ctJs:Dynamic = ct == null ? null : (ct.script ?? wrap(ct));
					call1(cb, ctJs, v);
				} catch (x:Dynamic) {
					Dom.current = was;
					throw x;
				}
				Dom.current = was;
			};
		}
		return e -> {
			var v:Dynamic = e.script ?? wrap(e);
			var was = Dom.current;
			Dom.current = e.inShadowTree ? null : v;
			try {
				var h:Dynamic = getNamed(cb, "handleEvent");
				if (!isCallable(h)) error("TypeError", "The listener's handleEvent is not a function");
				call1(h, cb, v);
			} catch (x:Dynamic) {
				Dom.current = was;
				throw x;
			}
			Dom.current = was;
		};
	}

	static function options(v:Dynamic):ListenerOptions {
		if (!isObject(v)) return bool(v) ? OPT_TRUE : OPT_FALSE;
		var signal:Dynamic = member(v, "signal"), passive:Dynamic = member(v, "passive");
		return {
			capture: memberBool(v, "capture"),
			once: memberBool(v, "once"),
			passive: absent(passive) ? null : bool(passive),
			signal: absent(signal) ? null : of(signal, AbortSignal, "AbortSignal")
		};
	}

	static function removeOptions(v:Dynamic):ListenerOptions
		return isObject(v) ? (memberBool(v, "capture") ? OPT_TRUE : OPT_FALSE) : (bool(v) ? OPT_TRUE : OPT_FALSE);

	public static function setup() {
		helder.engine.dom.EventTarget.inlineHandler = inlineHandler;
		var perf:Dynamic = null;
		var perfNow:Dynamic = null;
		var origin = haxe.Timer.stamp() * 1000;
		Event.now = () -> {
			if (perfNow == null) {
				perf = Builtins.globals.get("performance");
				if (perf != null) perfNow = getNamed(perf, "now");
			}
			return isCallable(perfNow) ? num(call0(perfNow, perf)) : haxe.Timer.stamp() * 1000 - origin;
		};
		Bind.register((x:Dynamic) -> {
			if (Std.isOfType(x, Event)) {
				var e:Event = cast x;
				return e.script ?? (e.script = object(e, eventProto(e)));
			}
			if (Std.isOfType(x, EventTarget)) {
				var t:EventTarget = cast x;
				if (t.script != null) return t.script;
				if (Std.isOfType(x, AbortSignal)) return t.script = new JsDom(proto("AbortSignal"), t);
				return null;
			}
			if (Std.isOfType(x, DOMException)) return new JsDom(proto("DOMException"), x);
			if (Std.isOfType(x, AbortController)) return new JsDom(proto("AbortController"), x);
			return null;
		});
		var et = iface("EventTarget", null, 0, (_, nt) -> {
			var t = new EventTarget();
			var o = new JsDom(protoFor(nt, "EventTarget"), t);
			t.script = o;
			return o;
		});
		plainOp(et, "addEventListener", 2, (t, a) -> {
			var et = target(t);
			var type = str(a[0]);
			var cb:Dynamic = a[1];
			if (cb != null && !absent(cb) && !isObject(cb)) return error("TypeError", "The callback provided as parameter 2 is not an object.");
			var opts = a.length < 3 ? OPT_FALSE : options(a[2]);
			if (cb != null && !absent(cb)) et.listen(type, callback(cb), cb, opts);
			return undef();
		});
		plainOp(et, "removeEventListener", 2, (t, a) -> {
			var et = target(t);
			var type = str(a[0]);
			var cb:Dynamic = a[1];
			if (cb != null && !absent(cb) && !isObject(cb)) return error("TypeError", "The callback provided as parameter 2 is not an object.");
			var opts = a.length < 3 ? OPT_FALSE : removeOptions(a[2]);
			if (cb != null && !absent(cb)) et.unlisten(type, cb, opts);
			return undef();
		});
		op(et, "dispatchEvent", 1, (t, a) -> target(t).dispatchEvent(of(a[0], Event, "Event")));

		var ev = iface("Event", null, 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(d == null ? new Event(str(a[0])) : new Event(str(a[0]), {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable"), composed: memberBool(d, "composed")}), nt, "Event");
		});
		constant(ev, "NONE", 0);
		constant(ev, "CAPTURING_PHASE", 1);
		constant(ev, "AT_TARGET", 2);
		constant(ev, "BUBBLING_PHASE", 3);
		readAttr(ev, "type", t -> event(t).type);
		readAttr(ev, "target", t -> {
			var x = event(t).target;
			var r:Dynamic = x == null ? null : (x.script ?? wrap(x));
			return r;
		});
		readAttr(ev, "srcElement", t -> {
			var x = event(t).target;
			var r:Dynamic = x == null ? null : (x.script ?? wrap(x));
			return r;
		});
		readAttr(ev, "currentTarget", t -> {
			var x = event(t).currentTarget;
			var r:Dynamic = x == null ? null : (x.script ?? wrap(x));
			return r;
		});
		plainOp(ev, "composedPath", 0, (t, _) -> list(cast event(t).composedPath()));
		readAttr(ev, "eventPhase", t -> int(event(t).eventPhase));
		plainOp(ev, "stopPropagation", 0, (t, _) -> {
			event(t).stopPropagation();
			return undef();
		});
		fastAttr(ev, "cancelBubble", t -> event(t).cancelBubble, (t, v) -> event(t).cancelBubble = bool(v));
		plainOp(ev, "stopImmediatePropagation", 0, (t, _) -> {
			event(t).stopImmediatePropagation();
			return undef();
		});
		readAttr(ev, "bubbles", t -> event(t).bubbles);
		readAttr(ev, "cancelable", t -> event(t).cancelable);
		fastAttr(ev, "returnValue", t -> event(t).returnValue, (t, v) -> event(t).returnValue = bool(v));
		plainOp(ev, "preventDefault", 0, (t, _) -> {
			event(t).preventDefault();
			return undef();
		});
		readAttr(ev, "defaultPrevented", t -> event(t).defaultPrevented);
		readAttr(ev, "composed", t -> event(t).composed);
		readAttr(ev, "timeStamp", t -> event(t).timeStamp);
		op(ev, "initEvent", 1, (t, a) -> {
			event(t).initEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)));
			return undef();
		});
		trusted = new Accessor(Builtins.native("get isTrusted", 0, (t, _, _) -> event(t).isTrusted), null);

		var custom = iface("CustomEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var detail = member(d, "detail");
			return made(new CustomEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed"),
				detail: absent(detail) ? null : detail
			}), nt, "CustomEvent");
		});
		readAttr(custom, "detail", t -> self(t, CustomEvent).detail);
		op(custom, "initCustomEvent", 1, (t, a) -> {
			var d = arg(a, 3);
			self(t, CustomEvent).initCustomEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), absent(d) ? null : d);
			return undef();
		});

		var ui = iface("UIEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(d == null ? new UIEvent(str(a[0])) : new UIEvent(str(a[0]), uiInit(d)), nt, "UIEvent");
		});
		readAttr(ui, "view", t -> {
			var v = self(t, UIEvent).view;
			return wrap(v);
		});
		readAttr(ui, "detail", t -> int(self(t, UIEvent).detail));
		readAttr(ui, "pseudoTarget", t -> {
			self(t, UIEvent);
			return null;
		});
		readAttr(ui, "which", t -> {
			var e = event(t);
			return Std.isOfType(e, KeyboardEvent) ? int((cast e : KeyboardEvent).which) : Std.isOfType(e, MouseEvent) ? (cast e : MouseEvent).button + 1.0 : 0.0;
		});
		op(ui, "initUIEvent", 1, (t, a) -> {
			self(t, UIEvent).initUIEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), view(arg(a, 3)), long(arg(a, 4)));
			return undef();
		});

		var focus = iface("FocusEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			if (d == null) return made(new FocusEvent(str(a[0])), nt, "FocusEvent");
			var i:Dynamic = uiInit(d);
			i.relatedTarget = related(member(d, "relatedTarget"));
			return made(new FocusEvent(str(a[0]), i), nt, "FocusEvent");
		});
		readAttr(focus, "relatedTarget", t -> wrap(self(t, FocusEvent).relatedTarget));

		var comp = iface("CompositionEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), i:Dynamic = uiInit(d);
			i.data = absent(member(d, "data")) ? "" : str(member(d, "data"));
			return made(new CompositionEvent(str(a[0]), i), nt, "CompositionEvent");
		});
		attr(comp, "data", t -> self(t, CompositionEvent).data);
		op(comp, "initCompositionEvent", 1, (t, a) -> {
			var e = self(t, CompositionEvent);
			if (e.dispatching) return undef();
			e.initUIEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), view(arg(a, 3)), 0);
			e.data = absent(arg(a, 4)) ? "" : str(a[4]);
			return undef();
		});

		var textEv = iface("TextEvent", "UIEvent");
		attr(textEv, "data", t -> self(t, TextEvent).data);
		op(textEv, "initTextEvent", 1, (t, a) -> {
			var e = self(t, TextEvent);
			if (e.dispatching) return undef();
			e.initUIEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), view(arg(a, 3)), 0);
			e.data = str(arg(a, 4));
			return undef();
		});

		var touchEv = iface("TouchEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new TouchEvent(str(a[0]), uiInit(d), memberBool(d, "altKey"), memberBool(d, "metaKey"), memberBool(d, "ctrlKey"),
				memberBool(d, "shiftKey")), nt, "TouchEvent");
		});
		attr(touchEv, "touches", t -> {
			self(t, TouchEvent);
			return array([]);
		});
		attr(touchEv, "targetTouches", t -> {
			self(t, TouchEvent);
			return array([]);
		});
		attr(touchEv, "changedTouches", t -> {
			self(t, TouchEvent);
			return array([]);
		});
		attr(touchEv, "altKey", t -> self(t, TouchEvent).altKey);
		attr(touchEv, "metaKey", t -> self(t, TouchEvent).metaKey);
		attr(touchEv, "ctrlKey", t -> self(t, TouchEvent).ctrlKey);
		attr(touchEv, "shiftKey", t -> self(t, TouchEvent).shiftKey);

		var hashEv = iface("HashChangeEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new HashChangeEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, absent(member(d, "oldURL")) ? "" : str(member(d, "oldURL")), absent(member(d, "newURL")) ? "" : str(member(d, "newURL"))), nt,
				"HashChangeEvent");
		});
		attr(hashEv, "oldURL", t -> self(t, HashChangeEvent).oldURL);
		attr(hashEv, "newURL", t -> self(t, HashChangeEvent).newURL);

		var glEv = iface("WebGLContextEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new WebGLContextEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, absent(member(d, "statusMessage")) ? "" : str(member(d, "statusMessage"))), nt, "WebGLContextEvent");
		});
		attr(glEv, "statusMessage", t -> self(t, WebGLContextEvent).statusMessage);

		var buEv = iface("BeforeUnloadEvent", "Event");
		attr(buEv, "returnValue", t -> self(t, BeforeUnloadEvent).beforeUnloadReturnValue,
			(t, v) -> self(t, BeforeUnloadEvent).beforeUnloadReturnValue = str(v));

		var popEv = iface("PopStateEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var s = member(d, "state");
			return made(new PopStateEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, absent(s) ? null : s), nt, "PopStateEvent");
		});
		attr(popEv, "state", t -> self(t, PopStateEvent).state);

		var ptEv = iface("PageTransitionEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new PageTransitionEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, memberBool(d, "persisted")), nt, "PageTransitionEvent");
		});
		attr(ptEv, "persisted", t -> self(t, PageTransitionEvent).persisted);

		var stEv = iface("StorageEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new StorageEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, absent(member(d, "key")) ? null : strOrNull(member(d, "key")),
				absent(member(d, "oldValue")) ? null : strOrNull(member(d, "oldValue")),
				absent(member(d, "newValue")) ? null : strOrNull(member(d, "newValue")),
				absent(member(d, "url")) ? "" : str(member(d, "url")),
				absent(member(d, "storageArea")) ? null : member(d, "storageArea")), nt, "StorageEvent");
		});
		attr(stEv, "key", t -> self(t, StorageEvent).key);
		attr(stEv, "oldValue", t -> self(t, StorageEvent).oldValue);
		attr(stEv, "newValue", t -> self(t, StorageEvent).newValue);
		attr(stEv, "url", t -> self(t, StorageEvent).url);
		attr(stEv, "storageArea", t -> self(t, StorageEvent).storageArea);

		iface("DeviceMotionEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new DeviceMotionEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}), nt, "DeviceMotionEvent");
		});
		iface("DeviceOrientationEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new DeviceOrientationEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}), nt, "DeviceOrientationEvent");
		});
		var animEv = iface("AnimationEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new AnimationEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed"),
				animationName: absent(member(d, "animationName")) ? "" : str(member(d, "animationName")),
				elapsedTime: finiteNumber(d, "elapsedTime"),
				pseudoElement: absent(member(d, "pseudoElement")) ? "" : str(member(d, "pseudoElement"))
			}), nt, "AnimationEvent");
		});
		attr(animEv, "animationName", t -> self(t, AnimationEvent).animationName);
		attr(animEv, "elapsedTime", t -> self(t, AnimationEvent).elapsedTime);
		attr(animEv, "pseudoElement", t -> self(t, AnimationEvent).pseudoElement);

		var gpEv = iface("GamepadEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var gp = member(d, "gamepad");
			return made(new GamepadEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, absent(gp) ? null : gp), nt, "GamepadEvent");
		});
		attr(gpEv, "gamepad", t -> self(t, GamepadEvent).gamepad);

		// (a form's submit: the button that submitted it)
		var submit = iface("SubmitEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), by = member(d, "submitter");
			return made(new helder.engine.dom.SubmitEvent(str(a[0]), {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")}, absent(by) || by == null ? null : of(by, helder.engine.dom.Element, "HTMLElement")), nt, "SubmitEvent");
		});
		attr(submit, "submitter", t -> wrap(self(t, helder.engine.dom.SubmitEvent).submitter));

		var mouse = iface("MouseEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(d == null ? new MouseEvent(str(a[0])) : new MouseEvent(str(a[0]), mouseInit(d)), nt, "MouseEvent");
		});
		mouseMembers(mouse);

		var drag = iface("DragEvent", "MouseEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var dt = member(d, "dataTransfer");
			return made(new DragEvent(str(a[0]), mouseInit(d), absent(dt) ? null : dt), nt, "DragEvent");
		});
		attr(drag, "dataTransfer", t -> self(t, DragEvent).dataTransfer);

		var wheel = iface("WheelEvent", "MouseEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), i:Dynamic = mouseInit(d);
			i.deltaX = number(d, "deltaX");
			i.deltaY = number(d, "deltaY");
			i.deltaZ = number(d, "deltaZ");
			i.deltaMode = absent(member(d, "deltaMode")) ? 0 : ulong(member(d, "deltaMode"));
			return made(new WheelEvent(str(a[0]), i), nt, "WheelEvent");
		});
		constant(wheel, "DOM_DELTA_PIXEL", 0);
		constant(wheel, "DOM_DELTA_LINE", 1);
		constant(wheel, "DOM_DELTA_PAGE", 2);
		attr(wheel, "deltaX", t -> self(t, WheelEvent).deltaX);
		attr(wheel, "deltaY", t -> self(t, WheelEvent).deltaY);
		attr(wheel, "deltaZ", t -> self(t, WheelEvent).deltaZ);
		attr(wheel, "deltaMode", t -> int(self(t, WheelEvent).deltaMode));

		var pointer = iface("PointerEvent", "MouseEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), i:Dynamic = mouseInit(d);
			i.pointerId = absent(member(d, "pointerId")) ? 0 : long(member(d, "pointerId"));
			i.width = absent(member(d, "width")) ? 1.0 : num(member(d, "width"));
			i.height = absent(member(d, "height")) ? 1.0 : num(member(d, "height"));
			i.pressure = number(d, "pressure");
			i.tangentialPressure = number(d, "tangentialPressure");
			var hasTiltX = !absent(member(d, "tiltX")), hasTiltY = !absent(member(d, "tiltY"));
			var hasAlt = !absent(member(d, "altitudeAngle")), hasAz = !absent(member(d, "azimuthAngle"));
			var tiltX = hasTiltX ? long(member(d, "tiltX")) : 0;
			var tiltY = hasTiltY ? long(member(d, "tiltY")) : 0;
			var altitude = hasAlt ? num(member(d, "altitudeAngle")) : Math.PI / 2;
			var azimuth = hasAz ? num(member(d, "azimuthAngle")) : 0.0;
			if ((hasTiltX || hasTiltY) && !hasAlt && !hasAz) {
				var radX = tiltX * Math.PI / 180;
				var radY = tiltY * Math.PI / 180;
				if (tiltX == 0 && tiltY == 0) {
					altitude = Math.PI / 2;
					azimuth = 0.0;
				} else {
					var tx = Math.tan(radX), ty = Math.tan(radY);
					azimuth = Math.atan2(ty, tx);
					if (azimuth < 0) azimuth += 2 * Math.PI;
					altitude = Math.atan(1 / Math.sqrt(tx * tx + ty * ty));
				}
			} else if ((hasAlt || hasAz) && !hasTiltX && !hasTiltY) {
				var tanAlt = Math.tan(altitude);
				if (altitude == 0) {
					tiltX = Math.cos(azimuth) > 0 ? 90 : (Math.cos(azimuth) < 0 ? -90 : 0);
					tiltY = Math.sin(azimuth) > 0 ? 90 : (Math.sin(azimuth) < 0 ? -90 : 0);
				} else {
					tiltX = Math.round(Math.atan(Math.cos(azimuth) / tanAlt) * 180 / Math.PI);
					tiltY = Math.round(Math.atan(Math.sin(azimuth) / tanAlt) * 180 / Math.PI);
				}
			}
			i.tiltX = tiltX;
			i.tiltY = tiltY;
			i.twist = absent(member(d, "twist")) ? 0 : ulong(member(d, "twist"));
			i.altitudeAngle = altitude;
			i.azimuthAngle = azimuth;
			i.pointerType = absent(member(d, "pointerType")) ? "" : str(member(d, "pointerType"));
			i.isPrimary = memberBool(d, "isPrimary");
			i.persistentDeviceId = absent(member(d, "persistentDeviceId")) ? 0 : long(member(d, "persistentDeviceId"));
			var ce = member(d, "coalescedEvents");
			if (!absent(ce)) i.coalescedEvents = [for (x in sequence(ce)) of(x, PointerEvent, "PointerEvent")];
			var pe = member(d, "predictedEvents");
			if (!absent(pe)) i.predictedEvents = [for (x in sequence(pe)) of(x, PointerEvent, "PointerEvent")];
			return made(new PointerEvent(str(a[0]), i), nt, "PointerEvent");
		});
		readAttr(pointer, "pointerId", t -> int(self(t, PointerEvent).pointerId));
		readAttr(pointer, "width", t -> self(t, PointerEvent).width);
		readAttr(pointer, "height", t -> self(t, PointerEvent).height);
		readAttr(pointer, "pressure", t -> self(t, PointerEvent).pressure);
		readAttr(pointer, "tangentialPressure", t -> self(t, PointerEvent).tangentialPressure);
		readAttr(pointer, "tiltX", t -> int(self(t, PointerEvent).tiltX));
		readAttr(pointer, "tiltY", t -> int(self(t, PointerEvent).tiltY));
		readAttr(pointer, "twist", t -> int(self(t, PointerEvent).twist));
		readAttr(pointer, "altitudeAngle", t -> self(t, PointerEvent).altitudeAngle);
		readAttr(pointer, "azimuthAngle", t -> self(t, PointerEvent).azimuthAngle);
		readAttr(pointer, "pointerType", t -> self(t, PointerEvent).pointerType);
		readAttr(pointer, "isPrimary", t -> self(t, PointerEvent).isPrimary);
		readAttr(pointer, "persistentDeviceId", t -> int(self(t, PointerEvent).persistentDeviceId));
		plainOp(pointer, "getCoalescedEvents", 0, (t, _) -> list(cast self(t, PointerEvent).coalescedEvents));
		plainOp(pointer, "getPredictedEvents", 0, (t, _) -> list(cast self(t, PointerEvent).predictedEvents));

		var key = iface("KeyboardEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			if (d == null) return made(new KeyboardEvent(str(a[0])), nt, "KeyboardEvent");
			var i:Dynamic = uiInit(d);
			var v:Dynamic = member(d, "key");
			i.key = absent(v) ? "" : str(v);
			v = member(d, "code");
			i.code = absent(v) ? "" : str(v);
			v = member(d, "location");
			i.location = absent(v) ? 0 : ulong(v);
			i.repeat = memberBool(d, "repeat");
			i.isComposing = memberBool(d, "isComposing");
			modifiersInit(d, i);
			v = member(d, "charCode");
			i.charCode = absent(v) ? 0 : ulong(v);
			v = member(d, "keyCode");
			i.keyCode = absent(v) ? 0 : ulong(v);
			v = member(d, "which");
			i.which = absent(v) ? 0 : ulong(v);
			return made(new KeyboardEvent(str(a[0]), i), nt, "KeyboardEvent");
		});
		constant(key, "DOM_KEY_LOCATION_STANDARD", 0);
		constant(key, "DOM_KEY_LOCATION_LEFT", 1);
		constant(key, "DOM_KEY_LOCATION_RIGHT", 2);
		constant(key, "DOM_KEY_LOCATION_NUMPAD", 3);
		readAttr(key, "key", t -> self(t, KeyboardEvent).key);
		readAttr(key, "code", t -> self(t, KeyboardEvent).code);
		readAttr(key, "location", t -> int(self(t, KeyboardEvent).location));
		readAttr(key, "ctrlKey", t -> self(t, KeyboardEvent).ctrlKey);
		readAttr(key, "shiftKey", t -> self(t, KeyboardEvent).shiftKey);
		readAttr(key, "altKey", t -> self(t, KeyboardEvent).altKey);
		readAttr(key, "metaKey", t -> self(t, KeyboardEvent).metaKey);
		readAttr(key, "repeat", t -> self(t, KeyboardEvent).repeat);
		readAttr(key, "isComposing", t -> self(t, KeyboardEvent).isComposing);
		readAttr(key, "charCode", t -> int(self(t, KeyboardEvent).charCode));
		readAttr(key, "keyCode", t -> int(self(t, KeyboardEvent).keyCode));
		plainOp(key, "getModifierState", 1, (t, a) -> self(t, KeyboardEvent).getModifierState(str(a[0])));
		op(key, "initKeyboardEvent", 1, (t, a) -> {
			self(t, KeyboardEvent).initKeyboardEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), view(arg(a, 3)),
				absent(arg(a, 4)) ? "" : str(a[4]), absent(arg(a, 5)) ? 0 : ulong(a[5]), bool(arg(a, 6)), bool(arg(a, 7)), bool(arg(a, 8)),
				bool(arg(a, 9)));
			return undef();
		});

		var input = iface("InputEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			if (d == null) return made(new InputEvent(str(a[0])), nt, "InputEvent");
			var i:Dynamic = uiInit(d);
			var data:Dynamic = member(d, "data");
			i.data = absent(data) ? null : strOrNull(data);
			var it:Dynamic = member(d, "inputType");
			i.inputType = absent(it) ? "" : str(it);
			i.isComposing = memberBool(d, "isComposing");
			return made(new InputEvent(str(a[0]), i), nt, "InputEvent");
		});
		readAttr(input, "data", t -> self(t, InputEvent).data);
		readAttr(input, "inputType", t -> self(t, InputEvent).inputType);
		readAttr(input, "isComposing", t -> self(t, InputEvent).isComposing);

		var tg = iface("ToggleEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new helder.engine.dom.TopLayer.ToggleEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				oldState: absent(member(d, "oldState")) ? "" : str(member(d, "oldState")),
				newState: absent(member(d, "newState")) ? "" : str(member(d, "newState")),
				source: of(member(d, "source"), Element, "Element", true)
			}), nt, "ToggleEvent");
		});
		attr(tg, "oldState", t -> self(t, helder.engine.dom.TopLayer.ToggleEvent).oldState);
		attr(tg, "newState", t -> self(t, helder.engine.dom.TopLayer.ToggleEvent).newState);
		attr(tg, "source", t -> {
			var e = self(t, helder.engine.dom.TopLayer.ToggleEvent);
			sourceOf(e, e.source);
		});
		var ce = iface("CommandEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), c = member(d, "command");
			return made(new CommandEvent(str(a[0]), {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable"), composed: memberBool(d, "composed")}, absent(c) ? "" : str(c), of(member(d, "source"), Element, "Element", true)), nt, "CommandEvent");
		});
		attr(ce, "command", t -> self(t, CommandEvent).command);
		attr(ce, "source", t -> {
			var e = self(t, CommandEvent);
			sourceOf(e, e.source);
		});
		helder.engine.dom.TopLayer.later = f -> helder.js.Promises.enqueue(f);

		var te = iface("TransitionEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new helder.engine.dom.TransitionEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				propertyName: absent(member(d, "propertyName")) ? "" : str(member(d, "propertyName")),
				elapsedTime: finiteNumber(d, "elapsedTime"),
				pseudoElement: absent(member(d, "pseudoElement")) ? "" : str(member(d, "pseudoElement"))
			}), nt, "TransitionEvent");
		});
		attr(te, "propertyName", t -> self(t, helder.engine.dom.TransitionEvent).propertyName);
		attr(te, "elapsedTime", t -> self(t, helder.engine.dom.TransitionEvent).elapsedTime);
		attr(te, "pseudoElement", t -> self(t, helder.engine.dom.TransitionEvent).pseudoElement);

		var exception = iface("DOMException", null, 0, (a, nt) -> {
			var e = new DOMException(absent(arg(a, 0)) ? "" : str(a[0]), absent(arg(a, 1)) ? "Error" : str(a[1]));
			return new JsDom(protoFor(nt, "DOMException"), e);
		});
		exception.reproto(Builtins.ErrorProto);
		attr(exception, "name", t -> self(t, DOMException).name);
		attr(exception, "message", t -> self(t, DOMException).message);
		attr(exception, "code", t -> int(self(t, DOMException).code));
		var codes = ["INDEX_SIZE_ERR", "DOMSTRING_SIZE_ERR", "HIERARCHY_REQUEST_ERR", "WRONG_DOCUMENT_ERR", "INVALID_CHARACTER_ERR", "NO_DATA_ALLOWED_ERR",
			"NO_MODIFICATION_ALLOWED_ERR", "NOT_FOUND_ERR", "NOT_SUPPORTED_ERR", "INUSE_ATTRIBUTE_ERR", "INVALID_STATE_ERR", "SYNTAX_ERR",
			"INVALID_MODIFICATION_ERR", "NAMESPACE_ERR", "INVALID_ACCESS_ERR", "VALIDATION_ERR", "TYPE_MISMATCH_ERR", "SECURITY_ERR", "NETWORK_ERR",
			"ABORT_ERR", "URL_MISMATCH_ERR", "QUOTA_EXCEEDED_ERR", "TIMEOUT_ERR", "INVALID_NODE_TYPE_ERR", "DATA_CLONE_ERR"];
		for (i in 0...codes.length) constant(exception, codes[i], i + 1);

		var controller = iface("AbortController", null, 0, (_, nt) -> new JsDom(protoFor(nt, "AbortController"), new AbortController()));
		attr(controller, "signal", t -> wrap(self(t, AbortController).signal));
		op(controller, "abort", 0, (t, a) -> {
			var r = arg(a, 0);
			self(t, AbortController).signal.signalAbort(absent(r) ? null : r, absent(r));
			return undef();
		});
		var signal = iface("AbortSignal", "EventTarget");
		var signals:JsObject = Builtins.globals.get("AbortSignal");
		Builtins.method(signals, "abort", 0, (_, a, _) -> {
			var r = arg(a, 0);
			return wrap(AbortSignal.abort(absent(r) ? null : r, absent(r)));
		});
		Builtins.method(signals, "any", 1, (_, a, _) -> wrap(AbortSignal.any([for (s in sequence(arg(a, 0))) of(s, AbortSignal, "AbortSignal")])));
		Builtins.method(signals, "timeout", 1, (_, a, _) -> {
			var s = new AbortController();
			var ms = num(arg(a, 0));
			call2(Builtins.globals.get("setTimeout"), undef(), Builtins.native("", 0, (_, _, _) -> {
				s.abort(wrap(new DOMException("signal timed out", "TimeoutError")));
				return undef();
			}), ms);
			return wrap(s.signal);
		});
		attr(signal, "aborted", t -> self(t, AbortSignal).aborted);
		attr(signal, "reason", t -> {
			var s = self(t, AbortSignal);
			return !s.aborted ? undef() : s.reason;
		});
		op(signal, "throwIfAborted", 0, (t, _) -> {
			var s = self(t, AbortSignal);
			if (s.aborted) throw s.reason;
			return undef();
		});
		handler(signal, "onabort", "abort");
		AbortSignal.abortError = () -> wrap(new DOMException("signal is aborted without reason", "AbortError"));
		EventTarget.report = Dom.report;
	}

	static var trusted:Accessor;

	// (an event's object: isTrusted its own, as [LegacyUnforgeable] makes it)
	public static function object(e:Event, proto:JsObject):JsDom {
		var o = new JsDom(proto, e);
		o.setOwn("isTrusted", trusted, Attr.LOCKED);
		return o;
	}

	static function made(e:Event, nt:Dynamic, name:String):Dynamic {
		var o = object(e, protoFor(nt, name));
		e.script = o;
		return o;
	}

	static function view(v:Dynamic):Null<Window> {
		if (v == null || absent(v)) return null;
		if (v == Dom.global) return Dom.window;
		return of(v, Window, "Window");
	}

	static function related(v:Dynamic):Null<EventTarget>
		return v == null || absent(v) ? null : v == Dom.global ? Dom.window : of(v, EventTarget, "EventTarget");

	static function number(d:Dynamic, name:String):Float {
		var v:Dynamic = member(d, name);
		return absent(v) ? 0.0 : num(v);
	}

	static function finiteNumber(d:Dynamic, name:String):Float {
		var v:Dynamic = member(d, name);
		if (absent(v)) return 0.0;
		var n = num(v);
		if (!Math.isFinite(n)) throw new DOMException("The provided double value is non-finite.", "TypeError");
		return n;
	}

	static function uiInit(d:Dynamic):Dynamic {
		if (d == null) return {bubbles: false, cancelable: false, composed: false, view: null, detail: 0};
		var det:Dynamic = member(d, "detail");
		return {
			bubbles: memberBool(d, "bubbles"),
			cancelable: memberBool(d, "cancelable"),
			composed: memberBool(d, "composed"),
			view: view(member(d, "view")),
			detail: absent(det) ? 0 : long(det)
		};
	}

	static function modifiersInit(d:Dynamic, i:Dynamic) {
		if (d == null) return;
		i.ctrlKey = memberBool(d, "ctrlKey");
		i.shiftKey = memberBool(d, "shiftKey");
		i.altKey = memberBool(d, "altKey");
		i.metaKey = memberBool(d, "metaKey");
		i.modifierAltGraph = memberBool(d, "modifierAltGraph");
		i.modifierCapsLock = memberBool(d, "modifierCapsLock");
		i.modifierFn = memberBool(d, "modifierFn");
		i.modifierFnLock = memberBool(d, "modifierFnLock");
		i.modifierHyper = memberBool(d, "modifierHyper");
		i.modifierNumLock = memberBool(d, "modifierNumLock");
		i.modifierScrollLock = memberBool(d, "modifierScrollLock");
		i.modifierSuper = memberBool(d, "modifierSuper");
		i.modifierSymbol = memberBool(d, "modifierSymbol");
		i.modifierSymbolLock = memberBool(d, "modifierSymbolLock");
	}

	static function mouseInit(d:Dynamic):Dynamic {
		var i:Dynamic = uiInit(d);
		if (d == null) return i;
		i.screenX = number(d, "screenX");
		i.screenY = number(d, "screenY");
		i.clientX = number(d, "clientX");
		i.clientY = number(d, "clientY");
		i.movementX = number(d, "movementX");
		i.movementY = number(d, "movementY");
		var btn:Dynamic = member(d, "button");
		i.button = absent(btn) ? 0 : long(btn);
		var btns:Dynamic = member(d, "buttons");
		i.buttons = absent(btns) ? 0 : ulong(btns);
		modifiersInit(d, i);
		i.relatedTarget = related(member(d, "relatedTarget"));
		return i;
	}

	static function mouseMembers(p:JsObject) {
		inline function m(t:Dynamic):MouseEvent
			return self(t, MouseEvent);
		readAttr(p, "screenX", t -> m(t).screenX);
		readAttr(p, "screenY", t -> m(t).screenY);
		readAttr(p, "clientX", t -> m(t).clientX);
		readAttr(p, "clientY", t -> m(t).clientY);
		readAttr(p, "x", t -> m(t).clientX);
		readAttr(p, "y", t -> m(t).clientY);
		readAttr(p, "pageX", t -> {
			var e = m(t);
			if (!e.dispatching) return e.clientX;
			var sx = getNamed(Dom.global, "scrollX");
			return e.clientX + (isNumber(sx) ? num(sx) : 0.0);
		});
		readAttr(p, "pageY", t -> {
			var e = m(t);
			if (!e.dispatching) return e.clientY;
			var sy = getNamed(Dom.global, "scrollY");
			return e.clientY + (isNumber(sy) ? num(sy) : 0.0);
		});
		readAttr(p, "offsetX", t -> {
			var e = m(t);
			if (e.dispatching && e.target != null && Std.isOfType(e.target, helder.engine.dom.Element)) {
				var wt = wrap(e.target);
				var rect = callNamed(wt, "getBoundingClientRect", []);
				if (isObject(rect)) {
					var left = getNamed(rect, "left");
					var cl = getNamed(wt, "clientLeft");
					return e.clientX - (isNumber(left) ? num(left) : 0.0) - (isNumber(cl) ? num(cl) : 0.0);
				}
			}
			if (!e.dispatching) return e.clientX;
			var sx = getNamed(Dom.global, "scrollX");
			return e.clientX + (isNumber(sx) ? num(sx) : 0.0);
		});
		readAttr(p, "offsetY", t -> {
			var e = m(t);
			if (e.dispatching && e.target != null && Std.isOfType(e.target, helder.engine.dom.Element)) {
				var wt = wrap(e.target);
				var rect = callNamed(wt, "getBoundingClientRect", []);
				if (isObject(rect)) {
					var top = getNamed(rect, "top");
					var ct = getNamed(wt, "clientTop");
					return e.clientY - (isNumber(top) ? num(top) : 0.0) - (isNumber(ct) ? num(ct) : 0.0);
				}
			}
			if (!e.dispatching) return e.clientY;
			var sy = getNamed(Dom.global, "scrollY");
			return e.clientY + (isNumber(sy) ? num(sy) : 0.0);
		});
		readAttr(p, "movementX", t -> m(t).movementX);
		readAttr(p, "movementY", t -> m(t).movementY);
		readAttr(p, "ctrlKey", t -> m(t).ctrlKey);
		readAttr(p, "shiftKey", t -> m(t).shiftKey);
		readAttr(p, "altKey", t -> m(t).altKey);
		readAttr(p, "metaKey", t -> m(t).metaKey);
		readAttr(p, "button", t -> int(m(t).button));
		readAttr(p, "buttons", t -> int(m(t).buttons));
		attr(p, "relatedTarget", t -> wrap(m(t).relatedTarget));
		op(p, "getModifierState", 1, (t, a) -> m(t).getModifierState(str(a[0])));
		op(p, "initMouseEvent", 1, (t, a) -> {
			var e = m(t);
			if (e.dispatching) return undef();
			e.initUIEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), view(arg(a, 3)), long(arg(a, 4)));
			e.screenX = long(arg(a, 5));
			e.screenY = long(arg(a, 6));
			e.clientX = long(arg(a, 7));
			e.clientY = long(arg(a, 8));
			e.ctrlKey = bool(arg(a, 9));
			e.altKey = bool(arg(a, 10));
			e.shiftKey = bool(arg(a, 11));
			e.metaKey = bool(arg(a, 12));
			e.button = long(arg(a, 13));
			e.relatedTarget = related(arg(a, 14));
			return undef();
		});
	}

	static function sourceOf(e:Event, source:Null<Element>):Dynamic
		return wrap(source == null || e.currentTarget == null ? source : @:privateAccess helder.engine.dom.Node.retarget(source, e.currentTarget));

	public static function eventProto(e:Event):JsObject
		return proto(if (Std.isOfType(e, Dom.ScriptError)) "ErrorEvent"
			else if (Std.isOfType(e, helder.engine.dom.TransitionEvent)) "TransitionEvent"
			else if (Std.isOfType(e, helder.engine.dom.ClipboardEvent)) "ClipboardEvent"
			else if (Std.isOfType(e, helder.engine.dom.TopLayer.ToggleEvent)) "ToggleEvent"
			else if (Std.isOfType(e, CommandEvent)) "CommandEvent"
			else if (Std.isOfType(e, helder.engine.dom.SubmitEvent)) "SubmitEvent"
			else if (Std.isOfType(e, HashChangeEvent)) "HashChangeEvent"
			else if (Std.isOfType(e, WebGLContextEvent)) "WebGLContextEvent"
			else if (Std.isOfType(e, BeforeUnloadEvent)) "BeforeUnloadEvent"
			else if (Std.isOfType(e, PopStateEvent)) "PopStateEvent"
			else if (Std.isOfType(e, PageTransitionEvent)) "PageTransitionEvent"
			else if (Std.isOfType(e, Violations.SecurityPolicyViolationEvent)) "SecurityPolicyViolationEvent"
			else if (Std.isOfType(e, StorageEvent)) "StorageEvent"
			else if (Std.isOfType(e, DeviceMotionEvent)) "DeviceMotionEvent"
			else if (Std.isOfType(e, DeviceOrientationEvent)) "DeviceOrientationEvent"
			else if (Std.isOfType(e, AnimationEvent)) "AnimationEvent"
			else if (Std.isOfType(e, GamepadEvent)) "GamepadEvent"
			else if (Std.isOfType(e, PointerEvent)) "PointerEvent"
			else if (Std.isOfType(e, WheelEvent)) "WheelEvent"
			else if (Std.isOfType(e, DragEvent)) "DragEvent"
			else if (Std.isOfType(e, MouseEvent)) "MouseEvent"
			else if (Std.isOfType(e, KeyboardEvent)) "KeyboardEvent"
			else if (Std.isOfType(e, FocusEvent)) "FocusEvent"
			else if (Std.isOfType(e, InputEvent)) "InputEvent"
			else if (Std.isOfType(e, CompositionEvent)) "CompositionEvent"
			else if (Std.isOfType(e, TextEvent)) "TextEvent"
			else if (Std.isOfType(e, TouchEvent)) "TouchEvent"
			else if (Std.isOfType(e, UIEvent)) "UIEvent"
			else if (Std.isOfType(e, CustomEvent)) "CustomEvent"
			else "Event");

	public static final WINDOW_FORWARDED = helder.core.Embed.words([
		"onblur", "onerror", "onfocus", "onload", "onresize", "onscroll", "onafterprint", "onbeforeprint", "onbeforeunload", "onhashchange", "onlanguagechange",
		"onmessage", "onmessageerror", "onoffline", "ononline", "onpagehide", "onpageshow", "onpopstate", "onrejectionhandled", "onstorage",
		"onunhandledrejection", "onunload"
	]);

	public static final GLOBAL_HANDLERS = helder.core.Embed.words([
		"onabort", "onauxclick", "onbeforeinput", "onbeforematch", "onbeforetoggle", "onblur", "oncancel", "oncanplay", "oncanplaythrough", "onchange", "oncommand",
		"onclick", "onclose", "oncontextlost", "oncontextmenu", "oncontextrestored", "oncopy", "oncuechange", "oncut", "ondblclick", "ondrag", "ondragend",
		"ondragenter", "ondragleave", "ondragover", "ondragstart", "ondrop", "ondurationchange", "onemptied", "onended", "onerror", "onfocus", "onfocusin",
		"onfocusout", "onformdata", "oninput", "oninvalid", "onkeydown", "onkeypress", "onkeyup", "onload", "onloadeddata", "onloadedmetadata", "onloadstart",
		"onmousedown", "onmouseenter", "onmouseleave", "onmousemove", "onmouseout", "onmouseover", "onmouseup", "onpaste", "onpause", "onplay", "onplaying",
		"onprogress", "onratechange", "onreset", "onresize", "onscroll", "onscrollend", "onsecuritypolicyviolation", "onseeked", "onseeking", "onselect",
		"onselectionchange", "onselectstart", "onslotchange", "onstalled", "onsubmit", "onsuspend", "ontimeupdate", "ontoggle", "onvolumechange", "onwaiting",
		"onwheel", "onanimationcancel", "onanimationend", "onanimationiteration", "onanimationstart", "ontransitioncancel", "ontransitionend",
		"ontransitionrun", "ontransitionstart", "onwebkitanimationend", "onwebkitanimationiteration", "onwebkitanimationstart", "onwebkittransitionend"
	]);

	public static final POINTER_HANDLERS = helder.core.Embed.words([
		"onpointerdown", "onpointerup", "onpointercancel", "onpointermove", "onpointerover", "onpointerout", "onpointerenter", "onpointerleave",
		"ongotpointercapture", "onlostpointercapture"
	]);

	static function handlerEventType(name:String, fallback:String):String
		return switch name {
			case "onwebkitanimationend": "webkitAnimationEnd";
			case "onwebkitanimationiteration": "webkitAnimationIteration";
			case "onwebkitanimationstart": "webkitAnimationStart";
			case "onwebkittransitionend": "webkitTransitionEnd";
			case _: fallback;
		}

	static function parseSimpleLiteral(s:String):{ok:Bool, value:Dynamic} {
		var t = StringTools.trim(s);
		if (t.length >= 2 && ((StringTools.startsWith(t, "'") && StringTools.endsWith(t, "'"))
				|| (StringTools.startsWith(t, '"') && StringTools.endsWith(t, '"')))) {
			var q = t.charAt(0);
			var inner = t.substr(1, t.length - 2);
			if (inner.indexOf(q) < 0 && inner.indexOf("\\") < 0) return {ok: true, value: inner};
		}
		if (t == "true") return {ok: true, value: true};
		if (t == "false") return {ok: true, value: false};
		if (t == "null") return {ok: true, value: null};
		if (t == "undefined") return {ok: true, value: undef()};
		var n = Std.parseFloat(t);
		if (!Math.isNaN(n) && ~/^-?(?:\d+\.?\d*|\.\d+)$/.match(t)) return {ok: true, value: n};
		return {ok: false, value: null};
	}

	// (compile an HTML event handler content attribute via Function when Eval is installed: the element, its
	// form and the document before the global scope, HTML 8.1.8.1; with a lightweight fallback for AOT builds
	// without dynamic eval)
	// (CSP's script-src-attr as an event handler attribute is set: blocked, no handler; checked once for its value)
	public static function refused(el:helder.engine.dom.Element, name:String, src:String):Bool {
		if (el.ownerDocument.csp == null) return false;
		var o:JsObject = wrap(el), key = "\x00csp " + name;
		if (o.getOwn(key) == src) return true;
		if (!helder.engine.dom.Policies.behavior(el, "script attribute", src)) return false;
		o.setOwn(key, src, Attr.HIDDEN);
		return true;
	}

	static function compileAttribute(el:helder.engine.dom.Element, name:String, src:String, onerror:Bool):Dynamic {
		var fnCtor = Builtins.globals.get("Function");
		if (fnCtor == null) return null;
		if (refused(el, name, src)) return null;
		return try {
			var parameters = onerror ? "event, source, lineno, colno, error" : "event";
			Builtins.markup++;
			var maker = try construct(fnCtor, ["document", "form", "element",
				'with (document) with (form) with (element) return function $name($parameters) {\n$src\n}'], fnCtor) catch (e:Dynamic) {
				Builtins.markup--;
				throw e;
			}
			Builtins.markup--;
			var form:Null<helder.engine.dom.Node> = el.parentNode;
			while (form != null && !(Std.isOfType(form, helder.engine.dom.Element) && (cast form : helder.engine.dom.Element).localName == "form")) form = form.parentNode;
			call(maker, undef(), [wrap(el.ownerDocument), form == null ? new JsObject(null) : wrap(form), wrap(el)]);
		} catch (e:Dynamic) {
			if (isObject(e) && getNamed(e, "name") == "EvalError") {
				var body = StringTools.trim(src);
				if (StringTools.endsWith(body, ";")) body = StringTools.trim(body.substr(0, body.length - 1));
				var arity = onerror ? 5 : 1;
				if (body == "" || body == "return") Builtins.native("", arity, (_, _, _) -> undef())
				else if (body == "return false") Builtins.native("", arity, (_, _, _) -> false)
				else if (body == "return true") Builtins.native("", arity, (_, _, _) -> true)
				else if (body == "return null") Builtins.native("", arity, (_, _, _) -> null)
				else {
					var assign = ~/^([A-Za-z_$][\w$]*)\.([A-Za-z_$][\w$]*)\s*=\s*(.+)$/;
					if (assign.match(body)) {
						var objName = assign.matched(1), propName = assign.matched(2);
						var lit = parseSimpleLiteral(assign.matched(3));
						if (lit.ok) Builtins.native("", arity, (t, _, _) -> {
							var recv:Dynamic = objName == "this" ? t : (objName == "window" || objName == "self" || objName == "globalThis") ? Dom.global : Builtins.globals.get(objName);
							if (isObject(recv)) putNamed(recv, propName, lit.value);
							return undef();
						}) else Builtins.native("", arity, (_, _, _) -> undef());
					} else Builtins.native("", arity, (_, _, _) -> undef());
				}
			} else null;
		}
	}

	static var inlineType = "";
	static var inlineName = "";

	// (markup a script parsed or cloned, innerHTML's: its handler listens before what scripts added)
	static function inlineHandler(at:EventTarget, type:String) {
		if (!Std.isOfType(at, helder.engine.dom.Element)) {
			if (Std.isOfType(at, Window)) bodyHandler(Dom.documentOf(at)?.body, "on" + type, type);
			return;
		}
		var el:helder.engine.dom.Element = cast at;
		if (!el.hasAttributes()) return;
		var isHtml = el.ns == Element.HTML && el.doc.isHTML;
		if (isHtml && (el._icState & Element.IC_DIRTY) == 0) {
			var known = (el._cachedId != null ? 1 : 0) + (el._cachedClass != null ? 1 : 0);
			var r = el.raw;
			if (r != null && el.attrs == null) {
				if (r.length == known * 5) return;
			} else if (el.attrs != null && el.attrs.length == known) {
				return;
			}
		}
		if (type != inlineType) {
			inlineType = type;
			inlineName = "on" + helder.engine.dom.Names.lower(type);
		}
		var name = inlineName;
		var src = isHtml ? el.valueByNamespace(null, name) : el.getAttribute(name);
		if (src == null) return;
		var o:JsDom = wrap(el);
		if (o.handlers != null && o.handlers.exists(name) || !has(o.proto, name)) return;
		if (WINDOW_FORWARDED.contains(name) && (el.localName == "body" || el.localName == "frameset")) return;
		Dom.within(el.ownerDocument?.defaultView, () -> {
			var fn = compileAttribute(el, name, src, false);
			if (fn != null) setHandler(o, name, type, fn, true);
		});
	}

	// (a window's handler that its body's markup gave it: <body onload>)
	static function bodyHandler(body:Null<helder.engine.dom.Element>, name:String, type:String) {
		var src = body == null ? null : body.getAttribute(name);
		if (src == null || !WINDOW_FORWARDED.contains(name)) return;
		var w = windowOf(body);
		if (Dom.handlers(w).exists(name)) return;
		Dom.within(body.ownerDocument?.defaultView, () -> {
			var fn = compileAttribute(body, name, src, name == "onerror");
			if (fn != null) setHandler(w, name, type, fn, true);
		});
	}

	static function setHandler(t:Dynamic, name:String, type:String, v:Dynamic, first = false) {
		var et = target(t), all = Dom.handlers(t);
		var h = all.get(name);
		var fn = isCallable(v) ? v : null;
		if (h == null) {
			if (fn == null) return;
			h = {fn: fn, key: null};
			all.set(name, h);
			var key = new JsObject(Builtins.ObjectProto);
			h.key = key;
			var cell = h;
			// (window.onerror and an ErrorEvent: called with its message, source, line, column and error,
			// true cancelling it, HTML's special case; else with the event, false cancelling it)
			var onerror = name == "onerror" && Std.isOfType(et, Window);
			et.listen(type, e -> {
				if (cell.fn == null) return;
				var v = wrap(e), was = Dom.current;
				Dom.current = e.inShadowTree ? null : v;
				try {
					if (onerror && Std.isOfType(e, Dom.ScriptError)) {
						var x:Dom.ScriptError = cast e;
						var r = call(cell.fn, wrap(e.currentTarget), [x.message, x.filename, int(x.lineno), int(x.colno), x.error]);
						if (r == true && e.cancelable) e.preventDefault();
					} else {
						var r = call1(cell.fn, wrap(e.currentTarget), v);
						if (r == false && e.cancelable) e.preventDefault();
					}
				} catch (x:Dynamic) {
					Dom.current = was;
					throw x;
				}
				Dom.current = was;
			}, key, first ? {first: true} : null);
		} else h.fn = fn;
	}

	public static function attrChanged(el:helder.engine.dom.Element, name:String, value:Null<String>) {
		if (!StringTools.startsWith(name, "on")) return;
		var isWindowHost = el.namespaceURI == helder.engine.dom.Namespaces.HTML && (el.localName == "body" || el.localName == "frameset");
		var forwarded = isWindowHost && WINDOW_FORWARDED.contains(name);
		var targetObj:Dynamic = forwarded ? windowOf(el) : wrap(el);
		var eventType = handlerEventType(name, name.substr(2));
		if (value == null) {
			setHandler(targetObj, name, eventType, null);
		} else {
			var fn = compileAttribute(el, name, value, forwarded && name == "onerror");
			if (fn != null) setHandler(targetObj, name, eventType, fn);
		}
	}

	// an event handler IDL attribute (onabort): the function listening, or null
	public static function handler(p:JsObject, name:String, type:String) {
		var eventType = handlerEventType(name, type);
		// (the window's own, or the body's markup's)
		function fromBody(t:Dynamic) {
			var w = target(t);
			if (Std.isOfType(w, Window)) bodyHandler(Dom.documentOf(w)?.body, name, eventType);
		}
		attr(p, name, t -> {
			fromBody(t);
			var all = Dom.handlers(t);
			var h = all.get(name);
			if (h != null) return h.fn;
			if (Std.isOfType(t, JsDom)) {
				var raw = (cast t : JsDom).target;
				if (Std.isOfType(raw, helder.engine.dom.Element)) {
					var el:helder.engine.dom.Element = cast raw, src = el.getAttribute(name);
					if (src != null) {
						var fn = compileAttribute(el, name, src, false);
						if (fn != null) {
							setHandler(t, name, eventType, fn);
							return fn;
						}
					}
				}
			}
			return null;
		}, (t, v) -> {
			if (!isCallable(v)) fromBody(t);
			setHandler(t, name, eventType, v);
		});
	}

	// (the window a body's handlers are: its frame's, else the program's)
	static function windowOf(el:helder.engine.dom.Element):Dynamic {
		var w = el.ownerDocument?.defaultView;
		return Std.isOfType(w, FrameWindow) ? wrap(w) : Dom.global;
	}

	// (HTMLBodyElement / HTMLFrameSetElement window-forwarding event handler IDL attribute)
	public static function forwardHandler(p:JsObject, name:String, type:String) {
		attr(p, name, t -> {
			var el = self(t, helder.engine.dom.Element);
			bodyHandler(el.ownerDocument?.body, name, type);
			var h = Dom.handlers(windowOf(el)).get(name);
			return h == null ? null : h.fn;
		}, (t, v) -> {
			var el = self(t, helder.engine.dom.Element);
			if (!isCallable(v)) bodyHandler(el.ownerDocument?.body, name, type);
			setHandler(windowOf(el), name, type, v);
		});
	}
}
