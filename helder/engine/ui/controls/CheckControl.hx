package helder.engine.ui.controls;

import helder.engine.canvas.Painter;
import helder.engine.dom.HTMLInputElement;
import helder.engine.ui.box.ReplacedContent;

// A checkbox's or a radio button's content, as macOS draws them: a rounded
// square or a circle, bordered, filled with the accent and marked (a tick,
// a dot) while checked; dimmed while disabled. Its activation (a click, Space)
// toggles a checkbox and checks a radio (activate: Page's), an input and a
// change event at it.
class CheckControl extends ReplacedContent {
	public final input:HTMLInputElement;

	static inline var ACCENT = 0xFF0A84FF;
	static inline var BORDER = 0xFF8E8E93;

	function new(el:HTMLInputElement) {
		input = el;
		resize(13, 13);
		el.shown = repaint;
	}

	@:world.links("checkbox and radio")
	public static function attach(el:HTMLInputElement) {
		if (el.type == "checkbox" || el.type == "radio") ReplacedContent.set(el, new CheckControl(el));
	}

	public static function of(el:Null<helder.engine.dom.Element>):Null<CheckControl>
		return el == null ? null : Std.downcast(ReplacedContent.of(el), CheckControl);

	// its activation: toggled (a radio: checked), then input and change
	override public function activate():Bool {
		if (input.disabled) return true;
		var radio = input.type == "radio";
		if (radio && input.checked) return true;
		input.checked = radio ? true : !input.checked;
		input.dispatchEvent(new helder.engine.dom.InputEvent("input", {bubbles: true, composed: true}));
		input.dispatchEvent(new helder.engine.dom.Event("change", {bubbles: true}));
		return true;
	}

	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float) {
		var up = Std.downcast(p, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var c = up.canvas, on = input.checked, radio = input.type == "radio", s = Math.min(w, h);
		var x0 = x + (w - s) / 2, y0 = y + (h - s) / 2, r = radio ? s / 2 : 3;
		var dim = input.disabled ? 0x80000000 : 0xFF000000;
		inline function a(c:Int):Int
			return (c & 0xFFFFFF) | ((((c >>> 24) * (dim >>> 24)) >> 8) << 24);
		if (on) c.rect(x0, y0, s, s, r, a(ACCENT), 0, 0) else c.rect(x0, y0, s, s, r, a(0xFFFFFFFF), 1, a(BORDER));
		if (!on) return;
		if (radio) {
			var d = s * 0.4;
			c.rect(x0 + (s - d) / 2, y0 + (s - d) / 2, d, d, d / 2, a(0xFFFFFFFF), 0, 0);
			return;
		}
		// (a tick: two strokes)
		var path = new Path();
		path.moveTo(x0 + s * 0.24, y0 + s * 0.52);
		path.lineTo(x0 + s * 0.42, y0 + s * 0.7);
		path.lineTo(x0 + s * 0.76, y0 + s * 0.3);
		c.path(path, null, {width: s * 0.14, paint: a(0xFFFFFFFF), cap: Round, join: Round});
	}
}
