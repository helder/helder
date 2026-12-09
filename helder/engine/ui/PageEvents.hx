package helder.engine.ui;

import helder.core.input.Event as OsEvent;

// A window's input events to its Page (UiWindow's, a test's): the pointer,
// the wheel, the keys and text, in its points (k pixels a point).
class PageEvents {
	public static function deliver(page:Page, e:OsEvent, k:Float) {
		switch e.kind {
			case MouseMove:
				page.pointerMove(e.x / k, e.y / k);
			// (a scroll the compositor took: its offsets the page's at the turn's start, Compositor.drain)
			case Scroll if (e.routed == 1):
			case Scroll:
				// (Shift turns a vertical wheel sideways, as browsers do)
				var dx = e.deltaX, dy = e.deltaY;
				if (e.mods & helder.core.input.Mods.SHIFT != 0 && dx == 0) {
					dx = dy;
					dy = 0;
				}
				page.wheel(e.x / k, e.y / k, dx / k, dy / k, e.eased, e.mods, e.phase, e.momentum);
			case MouseDown:
				page.pointerDown(e.x / k, e.y / k, e.button, 0, Mouse, 1.0, -1.0, e.mods);
			case MouseUp:
				page.pointerUp(e.x / k, e.y / k, e.button);
				if (e.button == 3) page.contextMenu(e.x / k, e.y / k);
			// (fingers and pens: the mouse's are its Mouse* events above)
			case PointerDown if (e.pointer.type != helder.core.input.PointerType.Mouse):
				var p = e.pointer;
				if (page.pointerDown(p.x / k, p.y / k, 1, p.id, p.type, p.pressure)) p.owner = helder.core.input.PointerOwner.Ui;
			case PointerMove if (e.pointer.type != helder.core.input.PointerType.Mouse):
				page.pointerMove(e.pointer.x / k, e.pointer.y / k, e.pointer.id, e.pointer.pressure);
			case PointerUp if (e.pointer.type != helder.core.input.PointerType.Mouse):
				page.pointerUp(e.pointer.x / k, e.pointer.y / k, 1, e.pointer.id);
			case PointerCancel if (e.pointer.type != helder.core.input.PointerType.Mouse):
				page.pointerCancel(e.pointer.id);
			case KeyDown:
				page.keyDown(e.key, e.mods);
			case KeyUp:
				page.keyUp(e.key, e.mods);
			case TextInput:
				page.textInput(e.text);
			case TextEditing:
				page.composition(e.text, e.x);
			case TextSelect:
				page.selectText(e.x, e.y);
			case TextReplace:
				page.replaceText(e.x, e.y, e.text);
			case _:
		}
	}
}
