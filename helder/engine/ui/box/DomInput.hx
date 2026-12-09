package helder.engine.ui.box;

import helder.engine.dom.Event as DomEvent;
import helder.engine.dom.EventTarget;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.PointerEvent;
import helder.engine.dom.WheelEvent;
import helder.engine.ui.Key;

// helder.engine.ui's input as the DOM's events (UI Events, Pointer Events),
// dispatched trusted at a document's elements: DocumentNode's
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
class DomInput {
	// the event dispatched at target: its default not prevented
	public static function fire(target:EventTarget, event:DomEvent):Bool {
		event.isTrusted = true;
		helder.engine.dom.Document.noted(target, event.type);
		return target.dispatch(event);
	}

	// a pointer event at (x, y) in the window, of a button (ui's: 1 left, 2 middle, 3 right; 0 none), the
	// mods held, its pointer's id, type and pressure; a mouse compatibility event's a MouseEvent
	public static function pointerAt(type:String, x:Float, y:Float, b:Int, mods:helder.core.input.Mods, id:Int, pointerType:helder.core.input.PointerType, pressure:Float,
			?related:EventTarget):MouseEvent {
		var edge = StringTools.endsWith(type, "enter") || StringTools.endsWith(type, "leave");
		var clicking = type == "click" || type == "auxclick" || type == "contextmenu";
		var pressing = StringTools.endsWith(type, "down") || StringTools.endsWith(type, "up") || clicking;
		var init:helder.engine.dom.PointerEvent.PointerEventInit = {
			bubbles: !edge,
			cancelable: !edge,
			composed: true,
			clientX: x,
			clientY: y,
			screenX: x,
			screenY: y,
			button: pressing ? button(b) : -1,
			buttons: b > 0 && type != "pointerup" && type != "mouseup" && !clicking ? 1 << button(b) : 0,
			ctrlKey: mods.has(Control),
			shiftKey: mods.has(Shift),
			altKey: mods.has(Alt),
			metaKey: mods.has(Meta),
			relatedTarget: related,
			pointerId: id + 1,
			pressure: pressure,
			pointerType: cast pointerType,
			isPrimary: id == 0,
			detail: clicking && type != "contextmenu" ? 1 : 0
		};
		return StringTools.startsWith(type, "mouse") ? new MouseEvent(type, init) : new PointerEvent(type, init);
	}

	public static function wheelAt(x:Float, y:Float, dx:Float, dy:Float, mods:helder.core.input.Mods):WheelEvent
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

	public static function key(type:String, k:Int, mods:helder.core.input.Mods):KeyboardEvent
		return new KeyboardEvent(type, {
			bubbles: true,
			cancelable: true,
			composed: true,
			key: keyName(k, mods.has(Shift)),
			code: codeName(k),
			keyCode: legacy(k),
			which: legacy(k),
			ctrlKey: mods.has(Control),
			shiftKey: mods.has(Shift),
			altKey: mods.has(Alt),
			metaKey: mods.has(Meta)
		});

	static final PUNCTUATION = ";=,-./`[\\]'";
	static final PUNCTUATION_CODES = [186, 187, 188, 189, 190, 191, 192, 219, 220, 221, 222];
	static final PUNCTUATION_NAMES = ["Semicolon", "Equal", "Comma", "Minus", "Period", "Slash", "Backquote", "BracketLeft", "Backslash", "BracketRight", "Quote"];

	// a key code as UI Events' legacy keyCode and which give it (a US layout's virtual key code; 0: none), what
	// pages still test, as Google's sign-in its Enter by 13
	public static function legacy(k:Int):Int
		return switch k {
			case Key.BACKSPACE: 8;
			case Key.TAB: 9;
			case Key.ENTER: 13;
			case Key.SHIFT | 0xFFE2: 16;
			case Key.CONTROL | 0xFFE4: 17;
			case Key.ALT | 0xFFEA: 18;
			case Key.ESCAPE: 27;
			case Key.PAGE_UP: 33;
			case Key.PAGE_DOWN: 34;
			case Key.END: 35;
			case Key.HOME: 36;
			case Key.LEFT: 37;
			case Key.UP: 38;
			case Key.RIGHT: 39;
			case Key.DOWN: 40;
			case Key.INSERT: 45;
			case Key.DELETE: 46;
			case Key.META | 0xFFE8 | 0xFFEB | 0xFFEC: 91;
			case Key.MENU: 93;
			case k if (k >= Key.F1 && k <= Key.F12): 112 + k - Key.F1;
			case k if (k >= "a".code && k <= "z".code): k - 32;
			case k if (k >= "A".code && k <= "Z".code || k >= "0".code && k <= "9".code || k == Key.SPACE): k;
			case k if (k < 0x80 && PUNCTUATION.indexOf(String.fromCharCode(k)) >= 0): PUNCTUATION_CODES[PUNCTUATION.indexOf(String.fromCharCode(k))];
			case _: 0;
		}

	// a key code as KeyboardEvent.code names its key on a US layout ("": none)
	public static function codeName(k:Int):String
		return switch k {
			case Key.SPACE: "Space";
			case Key.SHIFT | 0xFFE2: k == Key.SHIFT ? "ShiftLeft" : "ShiftRight";
			case Key.CONTROL | 0xFFE4: k == Key.CONTROL ? "ControlLeft" : "ControlRight";
			case Key.ALT | 0xFFEA: k == Key.ALT ? "AltLeft" : "AltRight";
			case Key.META | 0xFFE8 | 0xFFEB | 0xFFEC: k == Key.META || k == 0xFFEB ? "MetaLeft" : "MetaRight";
			case k if (k >= "a".code && k <= "z".code || k >= "A".code && k <= "Z".code): "Key" + String.fromCharCode(k).toUpperCase();
			case k if (k >= "0".code && k <= "9".code): "Digit" + String.fromCharCode(k);
			case k if (k < 0x80 && PUNCTUATION.indexOf(String.fromCharCode(k)) >= 0): PUNCTUATION_NAMES[PUNCTUATION.indexOf(String.fromCharCode(k))];
			case k if (k >= 0xFF00): switch keyName(k, false) {
					case "Unidentified": "";
					case name: name;
				}
			case _: "";
		}

	// (ui's 1 left, 2 middle, 3 right as the DOM's 0, 1, 2)
	static inline function button(b:Int):Int
		return b <= 1 ? 0 : b - 1;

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
