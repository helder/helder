package helder.engine.ui.controls;

import helder.engine.canvas.Painter;
import helder.engine.dom.HTMLInputElement;
import helder.engine.ui.box.ReplacedContent;

// A checkbox's or a radio button's fallback ReplacedContent (used in closed-world
// CompiledStyles pages; open-world documents use ControlShadow UA Shadow DOM).
// Styled with the active ControlPlatform's palette and geometry tokens; supports
// checked, indeterminate, and disabled states.
class CheckControl extends ReplacedContent {
	public final input:HTMLInputElement;

	function new(el:HTMLInputElement) {
		input = el;
		var m = ControlPlatform.theme(ControlPlatform.forDocument(el.ownerDocument)).metrics;
		var s = el.type == "radio" ? m.radioSize : m.checkSize;
		resize(s, s);
		el.shown = repaint;
	}

	@:world.links("checkbox and radio")
	public static function attach(el:HTMLInputElement) {
		if (el.type != "checkbox" && el.type != "radio") return;
		ReplacedContent.set(el, new CheckControl(el));
		// (its click toggles it: the DOM's activation behaviour)
		helder.engine.dom.HtmlActivation.use();
	}

	public static function of(el:Null<helder.engine.dom.Element>):Null<CheckControl>
		return el == null ? null : Std.downcast(ReplacedContent.of(el), CheckControl);

	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float) {
		var up = Std.downcast(p, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var theme = ControlPlatform.theme(ControlPlatform.forDocument(input.ownerDocument));
		var pal = theme.light, m = theme.metrics;
		var c = up.canvas, on = input.checked, radio = input.type == "radio", indet = !radio && input.indeterminate, s = Math.min(w, h);
		var x0 = x + (w - s) / 2, y0 = y + (h - s) / 2, r = radio ? s / 2 : m.checkRadius;
		var dim = input.disabled ? 0x80000000 : 0xFF000000;
		inline function a(col:Int):Int
			return (col & 0xFFFFFF) | ((((col >>> 24) * (dim >>> 24)) >> 8) << 24);
		if (radio && on && m.radioRingOnly) {
			c.rect(x0, y0, s, s, r, 0, m.radioBorder, a(pal.accentColor));
			var d = s * 0.44;
			c.rect(x0 + (s - d) / 2, y0 + (s - d) / 2, d, d, d / 2, a(pal.accentColor), 0, 0);
			return;
		}
		if (on || indet) c.rect(x0, y0, s, s, r, a(pal.accentColor), 0, 0)
		else c.rect(x0, y0, s, s, r, a(0xFFFFFFFF), m.checkBorder, a(pal.borderColor));
		if (!on && !indet) return;
		if (radio) {
			var d = s * 0.4;
			c.rect(x0 + (s - d) / 2, y0 + (s - d) / 2, d, d, d / 2, a(0xFFFFFFFF), 0, 0);
			return;
		}
		if (indet) {
			var dw = s * 0.56, dh = Math.max(1.5, s * 0.14);
			c.rect(x0 + (s - dw) / 2, y0 + (s - dh) / 2, dw, dh, dh / 2, a(0xFFFFFFFF), 0, 0);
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
