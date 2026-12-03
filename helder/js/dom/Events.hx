package helder.js.dom;

import helder.engine.dom.AbortController;
import helder.engine.dom.AbortSignal;
import helder.engine.dom.CustomEvent;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.engine.dom.EventTarget.ListenerOptions;
import helder.engine.dom.FocusEvent;
import helder.engine.dom.InputEvent;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.PointerEvent;
import helder.engine.dom.UIEvent;
import helder.engine.dom.WheelEvent;
import helder.engine.dom.Window;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// EventTarget, Event and its kinds, AbortController and AbortSignal,
// DOMException as a script sees them (DOM 2–3, UI Events, Pointer Events)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.AbortSignal)
@:access(helder.js.Builtins)
class Events {
	static function target(t:Dynamic):EventTarget {
		if (same(t, undef())) {
			var cur = Dom.defaultTarget != null ? Dom.defaultTarget() : null;
			return cur ?? Dom.window;
		}
		return t == Dom.global ? Dom.window : self(t, EventTarget);
	}

	static inline function event(t:Dynamic):Event
		return self(t, Event);

	// (a listener: a function called with the current target as this, or an object's handleEvent)
	public static function callback(cb:Dynamic):Event->Void
		return e -> {
			var v = wrap(e);
			var was = Dom.current;
			Dom.current = v;
			try {
				if (isCallable(cb)) call1(cb, wrap(e.currentTarget), v);
				else {
					var h = getNamed(cb, "handleEvent");
					if (!isCallable(h)) error("TypeError", "The listener's handleEvent is not a function");
					call1(h, cb, v);
				}
			} catch (x:Dynamic) {
				Dom.current = was;
				throw x;
			}
			Dom.current = was;
		};

	static function options(v:Dynamic):ListenerOptions {
		if (!isObject(v)) return {capture: bool(v)};
		var signal = member(v, "signal"), passive = member(v, "passive");
		return {
			capture: memberBool(v, "capture"),
			once: memberBool(v, "once"),
			passive: absent(passive) ? null : bool(passive),
			signal: absent(signal) ? null : of(signal, AbortSignal, "AbortSignal")
		};
	}

	public static function setup() {
		var et = iface("EventTarget", null, 0, (_, nt) -> new JsDom(protoFor(nt, "EventTarget"), new EventTarget()));
		op(et, "addEventListener", 2, (t, a) -> {
			var cb = a[1];
			if (cb != null && !isObject(cb)) return error("TypeError", "The callback provided as parameter 2 is not an object.");
			if (cb != null) target(t).listen(str(a[0]), callback(cb), cb, options(arg(a, 2)));
			return undef();
		});
		op(et, "removeEventListener", 2, (t, a) -> {
			if (a[1] != null) target(t).unlisten(str(a[0]), a[1], options(arg(a, 2)));
			return undef();
		});
		op(et, "dispatchEvent", 1, (t, a) -> target(t).dispatchEvent(of(a[0], Event, "Event")));

		var ev = iface("Event", null, 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new Event(str(a[0]), {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable"), composed: memberBool(d, "composed")}), nt, "Event");
		});
		constant(ev, "NONE", 0);
		constant(ev, "CAPTURING_PHASE", 1);
		constant(ev, "AT_TARGET", 2);
		constant(ev, "BUBBLING_PHASE", 3);
		attr(ev, "type", t -> event(t).type);
		attr(ev, "target", t -> wrap(event(t).target));
		attr(ev, "srcElement", t -> wrap(event(t).target));
		attr(ev, "currentTarget", t -> wrap(event(t).currentTarget));
		op(ev, "composedPath", 0, (t, _) -> list(cast event(t).composedPath()));
		attr(ev, "eventPhase", t -> int(event(t).eventPhase));
		op(ev, "stopPropagation", 0, (t, _) -> {
			event(t).stopPropagation();
			return undef();
		});
		attr(ev, "cancelBubble", t -> event(t).cancelBubble, (t, v) -> event(t).cancelBubble = bool(v));
		op(ev, "stopImmediatePropagation", 0, (t, _) -> {
			event(t).stopImmediatePropagation();
			return undef();
		});
		attr(ev, "bubbles", t -> event(t).bubbles);
		attr(ev, "cancelable", t -> event(t).cancelable);
		attr(ev, "returnValue", t -> event(t).returnValue, (t, v) -> event(t).returnValue = bool(v));
		op(ev, "preventDefault", 0, (t, _) -> {
			event(t).preventDefault();
			return undef();
		});
		attr(ev, "defaultPrevented", t -> event(t).defaultPrevented);
		attr(ev, "composed", t -> event(t).composed);
		attr(ev, "timeStamp", t -> event(t).timeStamp);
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
		attr(custom, "detail", t -> self(t, CustomEvent).detail);
		op(custom, "initCustomEvent", 1, (t, a) -> {
			var d = arg(a, 3);
			self(t, CustomEvent).initCustomEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), absent(d) ? null : d);
			return undef();
		});

		var ui = iface("UIEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new UIEvent(str(a[0]), uiInit(d)), nt, "UIEvent");
		});
		attr(ui, "view", t -> {
			var v = self(t, UIEvent).view;
			return v == null ? null : Dom.global;
		});
		attr(ui, "detail", t -> int(self(t, UIEvent).detail));
		attr(ui, "which", t -> {
			var e = event(t);
			return Std.isOfType(e, KeyboardEvent) ? 0.0 : Std.isOfType(e, MouseEvent) ? (cast e : MouseEvent).button + 1.0 : 0.0;
		});
		op(ui, "initUIEvent", 1, (t, a) -> {
			self(t, UIEvent).initUIEvent(str(a[0]), bool(arg(a, 1)), bool(arg(a, 2)), view(arg(a, 3)), long(arg(a, 4)));
			return undef();
		});

		var focus = iface("FocusEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), i:Dynamic = uiInit(d);
			i.relatedTarget = related(member(d, "relatedTarget"));
			return made(new FocusEvent(str(a[0]), i), nt, "FocusEvent");
		});
		attr(focus, "relatedTarget", t -> wrap(self(t, FocusEvent).relatedTarget));

		// (a form's submit: the button that submitted it)
		var submit = iface("SubmitEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), by = member(d, "submitter");
			return made(new helder.engine.dom.SubmitEvent(str(a[0]), {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")}, absent(by) || by == null ? null : of(by, helder.engine.dom.Element, "HTMLElement")), nt, "SubmitEvent");
		});
		attr(submit, "submitter", t -> wrap(self(t, helder.engine.dom.SubmitEvent).submitter));

		var mouse = iface("MouseEvent", "UIEvent", 1, (a, nt) -> made(new MouseEvent(str(a[0]), mouseInit(dict(arg(a, 1)))), nt, "MouseEvent"));
		mouseMembers(mouse);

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
			i.pointerType = absent(member(d, "pointerType")) ? "" : str(member(d, "pointerType"));
			i.isPrimary = memberBool(d, "isPrimary");
			return made(new PointerEvent(str(a[0]), i), nt, "PointerEvent");
		});
		attr(pointer, "pointerId", t -> int(self(t, PointerEvent).pointerId));
		attr(pointer, "width", t -> self(t, PointerEvent).width);
		attr(pointer, "height", t -> self(t, PointerEvent).height);
		attr(pointer, "pressure", t -> self(t, PointerEvent).pressure);
		attr(pointer, "tangentialPressure", t -> 0.0);
		attr(pointer, "tiltX", t -> 0.0);
		attr(pointer, "tiltY", t -> 0.0);
		attr(pointer, "twist", t -> 0.0);
		attr(pointer, "altitudeAngle", t -> Math.PI / 2);
		attr(pointer, "azimuthAngle", t -> 0.0);
		attr(pointer, "pointerType", t -> self(t, PointerEvent).pointerType);
		attr(pointer, "isPrimary", t -> self(t, PointerEvent).isPrimary);
		attr(pointer, "persistentDeviceId", t -> 0.0);
		op(pointer, "getCoalescedEvents", 0, (t, _) -> array([]));
		op(pointer, "getPredictedEvents", 0, (t, _) -> array([]));

		var key = iface("KeyboardEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), i:Dynamic = uiInit(d);
			i.key = absent(member(d, "key")) ? "" : str(member(d, "key"));
			i.code = absent(member(d, "code")) ? "" : str(member(d, "code"));
			i.location = absent(member(d, "location")) ? 0 : ulong(member(d, "location"));
			i.repeat = memberBool(d, "repeat");
			i.isComposing = memberBool(d, "isComposing");
			i.ctrlKey = memberBool(d, "ctrlKey");
			i.shiftKey = memberBool(d, "shiftKey");
			i.altKey = memberBool(d, "altKey");
			i.metaKey = memberBool(d, "metaKey");
			return made(new KeyboardEvent(str(a[0]), i), nt, "KeyboardEvent");
		});
		constant(key, "DOM_KEY_LOCATION_STANDARD", 0);
		constant(key, "DOM_KEY_LOCATION_LEFT", 1);
		constant(key, "DOM_KEY_LOCATION_RIGHT", 2);
		constant(key, "DOM_KEY_LOCATION_NUMPAD", 3);
		attr(key, "key", t -> self(t, KeyboardEvent).key);
		attr(key, "code", t -> self(t, KeyboardEvent).code);
		attr(key, "location", t -> int(self(t, KeyboardEvent).location));
		attr(key, "ctrlKey", t -> self(t, KeyboardEvent).ctrlKey);
		attr(key, "shiftKey", t -> self(t, KeyboardEvent).shiftKey);
		attr(key, "altKey", t -> self(t, KeyboardEvent).altKey);
		attr(key, "metaKey", t -> self(t, KeyboardEvent).metaKey);
		attr(key, "repeat", t -> self(t, KeyboardEvent).repeat);
		attr(key, "isComposing", t -> self(t, KeyboardEvent).isComposing);
		attr(key, "charCode", t -> 0.0);
		attr(key, "keyCode", t -> 0.0);
		op(key, "getModifierState", 1, (t, a) -> self(t, KeyboardEvent).getModifierState(str(a[0])));

		var input = iface("InputEvent", "UIEvent", 1, (a, nt) -> {
			var d = dict(arg(a, 1)), i:Dynamic = uiInit(d);
			var data = member(d, "data");
			i.data = absent(data) ? null : strOrNull(data);
			i.inputType = absent(member(d, "inputType")) ? "" : str(member(d, "inputType"));
			i.isComposing = memberBool(d, "isComposing");
			return made(new InputEvent(str(a[0]), i), nt, "InputEvent");
		});
		attr(input, "data", t -> self(t, InputEvent).data);
		attr(input, "inputType", t -> self(t, InputEvent).inputType);
		attr(input, "isComposing", t -> self(t, InputEvent).isComposing);

		var tg = iface("ToggleEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new helder.engine.dom.TopLayer.ToggleEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				oldState: absent(member(d, "oldState")) ? "" : str(member(d, "oldState")),
				newState: absent(member(d, "newState")) ? "" : str(member(d, "newState"))
			}), nt, "ToggleEvent");
		});
		attr(tg, "oldState", t -> self(t, helder.engine.dom.TopLayer.ToggleEvent).oldState);
		attr(tg, "newState", t -> self(t, helder.engine.dom.TopLayer.ToggleEvent).newState);
		helder.engine.dom.TopLayer.later = f -> helder.js.Promises.enqueue(f);

		var te = iface("TransitionEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			return made(new helder.engine.dom.TransitionEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				propertyName: absent(member(d, "propertyName")) ? "" : str(member(d, "propertyName")),
				elapsedTime: number(d, "elapsedTime"),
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
			self(t, AbortController).abort(absent(r) ? null : r);
			return undef();
		});
		var signal = iface("AbortSignal", "EventTarget");
		var signals:JsObject = Builtins.globals.get("AbortSignal");
		Builtins.method(signals, "abort", 0, (_, a, _) -> {
			var r = arg(a, 0);
			return wrap(AbortSignal.abort(absent(r) ? null : r));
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
			var r = self(t, AbortSignal).reason;
			return r == null ? undef() : r;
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
		return error("TypeError", "parameter is not of type 'Window'.");
	}

	static function related(v:Dynamic):Null<EventTarget>
		return v == null || absent(v) ? null : v == Dom.global ? Dom.window : of(v, EventTarget, "EventTarget");

	static function number(d:Dynamic, name:String):Float {
		var v = member(d, name);
		return absent(v) ? 0.0 : num(v);
	}

	static function uiInit(d:Dynamic):Dynamic
		return {
			bubbles: memberBool(d, "bubbles"),
			cancelable: memberBool(d, "cancelable"),
			composed: memberBool(d, "composed"),
			view: view(member(d, "view")),
			detail: absent(member(d, "detail")) ? 0 : long(member(d, "detail"))
		};

	static function mouseInit(d:Dynamic):Dynamic {
		var i:Dynamic = uiInit(d);
		i.screenX = number(d, "screenX");
		i.screenY = number(d, "screenY");
		i.clientX = number(d, "clientX");
		i.clientY = number(d, "clientY");
		i.button = absent(member(d, "button")) ? 0 : long(member(d, "button"));
		i.buttons = absent(member(d, "buttons")) ? 0 : ulong(member(d, "buttons"));
		i.ctrlKey = memberBool(d, "ctrlKey");
		i.shiftKey = memberBool(d, "shiftKey");
		i.altKey = memberBool(d, "altKey");
		i.metaKey = memberBool(d, "metaKey");
		i.relatedTarget = related(member(d, "relatedTarget"));
		return i;
	}

	static function mouseMembers(p:JsObject) {
		inline function m(t:Dynamic):MouseEvent
			return self(t, MouseEvent);
		attr(p, "screenX", t -> m(t).screenX);
		attr(p, "screenY", t -> m(t).screenY);
		attr(p, "clientX", t -> m(t).clientX);
		attr(p, "clientY", t -> m(t).clientY);
		attr(p, "x", t -> m(t).clientX);
		attr(p, "y", t -> m(t).clientY);
		attr(p, "pageX", t -> m(t).clientX);
		attr(p, "pageY", t -> m(t).clientY);
		attr(p, "offsetX", t -> m(t).clientX);
		attr(p, "offsetY", t -> m(t).clientY);
		attr(p, "movementX", t -> 0.0);
		attr(p, "movementY", t -> 0.0);
		attr(p, "ctrlKey", t -> m(t).ctrlKey);
		attr(p, "shiftKey", t -> m(t).shiftKey);
		attr(p, "altKey", t -> m(t).altKey);
		attr(p, "metaKey", t -> m(t).metaKey);
		attr(p, "button", t -> int(m(t).button));
		attr(p, "buttons", t -> int(m(t).buttons));
		attr(p, "relatedTarget", t -> wrap(m(t).relatedTarget));
		op(p, "getModifierState", 1, (t, a) -> {
			var e = m(t);
			return switch str(a[0]) {
				case "Control": e.ctrlKey;
				case "Shift": e.shiftKey;
				case "Alt": e.altKey;
				case "Meta": e.metaKey;
				case _: false;
			}
		});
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

	// an event handler IDL attribute (onabort): the function listening, or null
	public static function handler(p:JsObject, name:String, type:String) {
		attr(p, name, t -> {
			var h = Dom.handlers(t).get(name);
			return h == null ? null : h.fn;
		}, (t, v) -> {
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
				var onerror = name == "onerror" && et == Dom.window;
				et.listen(type, e -> {
					if (cell.fn == null) return;
					var v = wrap(e), was = Dom.current;
					Dom.current = v;
					try {
						if (onerror && Std.isOfType(e, Dom.ScriptError)) {
							var x:Dom.ScriptError = cast e;
							var r = call(cell.fn, wrap(e.currentTarget), [x.message, "", 0.0, 0.0, x.error]);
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
				}, key);
			} else h.fn = fn;
		});
	}
}
