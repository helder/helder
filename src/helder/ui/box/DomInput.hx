package helder.ui.box;

import helder.dom.Event as DomEvent;
import helder.dom.EventTarget;
import helder.dom.KeyboardEvent;
import helder.dom.PointerEvent;
import helder.dom.WheelEvent;
import helder.ui.Event;
import helder.ui.Key;

// helder.ui's input as the DOM's events (UI Events, Pointer Events),
// dispatched trusted at a document's elements: DocumentNode's
@:access(helder.dom.EventTarget)
@:access(helder.dom.Event)
class DomInput {
	// the event dispatched at target: its default not prevented
	public static function fire(target:EventTarget, event:DomEvent):Bool {
		event.isTrusted = true;
		return target.dispatch(event);
	}

	// pointerdown, pointermove, pointerup..., and their mouse events (a mouse's, a pen's or a finger's)
	public static function pointer(type:String, e:Event, ?related:EventTarget):PointerEvent {
		var edge = StringTools.endsWith(type, "enter") || StringTools.endsWith(type, "leave");
		var pressing = StringTools.endsWith(type, "down") || StringTools.endsWith(type, "up") || type == "click";
		return new PointerEvent(type, {
			bubbles: !edge,
			cancelable: !edge,
			composed: true,
			clientX: e.localX,
			clientY: e.localY,
			screenX: e.x,
			screenY: e.y,
			button: pressing ? button(e.button) : -1,
			buttons: e.button > 0 && type != "pointerup" && type != "mouseup" && type != "click" ? 1 << button(e.button) : 0,
			ctrlKey: e.mods.has(Control),
			shiftKey: e.mods.has(Shift),
			altKey: e.mods.has(Alt),
			metaKey: e.mods.has(Meta),
			relatedTarget: related,
			pointerId: e.pointerId + 1,
			pressure: e.pressure,
			pointerType: cast e.pointerType,
			isPrimary: e.isPrimary,
			detail: type == "click" ? 1 : 0
		});
	}

	// a pointer event at (x, y) in the window, of a button (ui's: 1 left, 2 middle, 3 right; 0 none), the
	// mods held, its pointer's id, type and pressure
	public static function pointerAt(type:String, x:Float, y:Float, b:Int, mods:helder.os.Mods, id:Int, pointerType:helder.os.PointerType, pressure:Float,
			?related:EventTarget):PointerEvent {
		var edge = StringTools.endsWith(type, "enter") || StringTools.endsWith(type, "leave");
		var pressing = StringTools.endsWith(type, "down") || StringTools.endsWith(type, "up") || type == "click";
		return new PointerEvent(type, {
			bubbles: !edge,
			cancelable: !edge,
			composed: true,
			clientX: x,
			clientY: y,
			screenX: x,
			screenY: y,
			button: pressing ? button(b) : -1,
			buttons: b > 0 && type != "pointerup" && type != "mouseup" && type != "click" ? 1 << button(b) : 0,
			ctrlKey: mods.has(Control),
			shiftKey: mods.has(Shift),
			altKey: mods.has(Alt),
			metaKey: mods.has(Meta),
			relatedTarget: related,
			pointerId: id + 1,
			pressure: pressure,
			pointerType: cast pointerType,
			isPrimary: id == 0,
			detail: type == "click" ? 1 : 0
		});
	}

	public static function wheelAt(x:Float, y:Float, dx:Float, dy:Float, mods:helder.os.Mods):WheelEvent
		return new WheelEvent("wheel", {
			bubbles: true,
			cancelable: true,
			composed: true,
			clientX: x,
			clientY: y,
			deltaX: dx,
			deltaY: dy,
			ctrlKey: mods.has(Control),
			shiftKey: mods.has(Shift),
			altKey: mods.has(Alt),
			metaKey: mods.has(Meta)
		});

	public static function key(type:String, k:Int, mods:helder.os.Mods):KeyboardEvent
		return new KeyboardEvent(type, {
			bubbles: true,
			cancelable: true,
			composed: true,
			key: keyName(k, mods.has(Shift)),
			ctrlKey: mods.has(Control),
			shiftKey: mods.has(Shift),
			altKey: mods.has(Alt),
			metaKey: mods.has(Meta)
		});

	// (ui's 1 left, 2 middle, 3 right as the DOM's 0, 1, 2)
	static inline function button(b:Int):Int
		return b <= 1 ? 0 : b - 1;

	public static function wheel(e:Event):WheelEvent
		return new WheelEvent("wheel", {
			bubbles: true,
			cancelable: true,
			composed: true,
			clientX: e.localX,
			clientY: e.localY,
			deltaX: e.deltaX,
			deltaY: e.deltaY,
			ctrlKey: e.mods.has(Control),
			shiftKey: e.mods.has(Shift),
			altKey: e.mods.has(Alt),
			metaKey: e.mods.has(Meta)
		});

	public static function keyboard(type:String, e:Event):KeyboardEvent
		return new KeyboardEvent(type, {
			bubbles: true,
			cancelable: true,
			composed: true,
			key: keyName(e.key, e.mods.has(Shift)),
			ctrlKey: e.mods.has(Control),
			shiftKey: e.mods.has(Shift),
			altKey: e.mods.has(Alt),
			metaKey: e.mods.has(Meta)
		});

	// a key code (X11's KeySym) as KeyboardEvent.key names it
	public static function keyName(k:Int, shift:Bool):String
		return switch k {
			case Key.BACKSPACE: "Backspace";
			case Key.TAB: "Tab";
			case Key.ENTER: "Enter";
			case Key.ESCAPE: "Escape";
			case Key.HOME: "Home";
			case Key.LEFT: "ArrowLeft";
			case Key.UP: "ArrowUp";
			case Key.RIGHT: "ArrowRight";
			case Key.DOWN: "ArrowDown";
			case Key.PAGE_UP: "PageUp";
			case Key.PAGE_DOWN: "PageDown";
			case Key.END: "End";
			case Key.INSERT: "Insert";
			case Key.MENU: "ContextMenu";
			case Key.DELETE: "Delete";
			case Key.SHIFT | 0xFFE2: "Shift";
			case Key.CONTROL | 0xFFE4: "Control";
			case Key.ALT | 0xFFEA: "Alt";
			case Key.META | 0xFFE8 | 0xFFEB | 0xFFEC: "Meta";
			case k if (k >= 0xFFBE && k <= 0xFFC9): "F" + (k - 0xFFBE + 1);
			case k if (k >= 0x20 && k < 0xFF00):
				var s = String.fromCharCode(k);
				shift ? s.toUpperCase() : s;
			case _: "Unidentified";
		}
}
