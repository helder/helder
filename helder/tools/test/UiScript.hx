package helder.tools.test;

import helder.engine.ui.Key;
import helder.engine.ui.Page;

@:noCompletion
@:typescript
class UiScript {
	// a window's document of no window (tests), its text helder's own (the same on every system)
	public static function headless(width:Float, height:Float):Page {
		helder.engine.text.Shaping.engine = helder.engine.text.Shaping.HELDER;
		return new Page(width, height);
	}

	// content rendered into its document's body and laid out (dispose removes it)
	public static function mount(page:Page, content:helder.app.view.View):Void->Void {
		var dispose = helder.app.view.Render.render(content, page.document.body);
		page.update();
		return dispose;
	}

	public static function layout(page:Page):Void
		page.update();

	// each keystroke of keys pressed ("ctrl-k enter"): its modifiers, then a key's name or character
	public static function type(page:Page, keys:String):Void
		for (stroke in keys.split(" ")) {
			if (stroke == "") continue;
			var parts = stroke.split("-"), mods = 0, name = parts.pop();
			for (m in parts) mods |= switch m.toLowerCase() {
				case "shift": 1;
				case "ctrl" | "control": 2;
				case "alt" | "option": 4;
				case "cmd" | "meta" | "super": 8;
				case _: 0;
			}
			var key = switch name.toLowerCase() {
				case "enter" | "return": Key.ENTER;
				case "tab": Key.TAB;
				case "space": Key.SPACE;
				case "backspace": Key.BACKSPACE;
				case "escape" | "esc": Key.ESCAPE;
				case _: StringTools.fastCodeAt(name.toLowerCase(), 0);
			}
			page.keyDown(key, mods);
			page.keyUp(key, mods);
		}
}
