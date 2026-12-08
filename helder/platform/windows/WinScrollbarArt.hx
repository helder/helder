package helder.platform.windows;

import helder.core.Color;

// Windows 11 Fluent scrollbars drawn into a page (Page.scrollbarArt):
// always-visible 14px gutter with a subtle tinted track, 1px hairline inner
// border, crisp triangular stepper arrows at both ends, and a centered capsule
// thumb (6px at rest, expanding to 8px on hover/drag) in light and dark themes.
class WinScrollbarArt implements helder.engine.ui.scroll.ScrollbarArt {
	static inline var GUTTER = 14.0;
	static inline var THUMB_REST = 6.0;
	static inline var THUMB_ACTIVE = 8.0;
	static inline var INSET_REST = 4.0;
	static inline var INSET_ACTIVE = 3.0;
	static inline var ARROW_ZONE = 13.0;

	// Windows 11 Fluent light palette
	static inline var LIGHT_TRACK:Color = 0xF2F9F9F9;
	static inline var LIGHT_TRACK_HOVER:Color = 0xFFF3F3F3;
	static inline var LIGHT_BORDER:Color = 0x16000000;
	static inline var LIGHT_THUMB:Color = 0x7A000000;
	static inline var LIGHT_THUMB_ACTIVE:Color = 0x9C000000;
	static inline var LIGHT_ARROW:Color = 0x73000000;
	static inline var LIGHT_ARROW_ACTIVE:Color = 0xA8000000;

	// Windows 11 Fluent dark palette
	static inline var DARK_TRACK:Color = 0xEB2C2C2C;
	static inline var DARK_TRACK_HOVER:Color = 0xFF323232;
	static inline var DARK_BORDER:Color = 0x18FFFFFF;
	static inline var DARK_THUMB:Color = 0x7FFFFFFF;
	static inline var DARK_THUMB_ACTIVE:Color = 0xB3FFFFFF;
	static inline var DARK_ARROW:Color = 0x7AFFFFFF;
	static inline var DARK_ARROW_ACTIVE:Color = 0xBAFFFFFF;

	static final REST_METRICS = [GUTTER, THUMB_REST, INSET_REST];
	static final ACTIVE_METRICS = [GUTTER, THUMB_ACTIVE, INSET_ACTIVE];

	public function new() {}

	public function metrics(overlay:Bool):Array<Float>
		return overlay ? REST_METRICS : ACTIVE_METRICS;

	public function paint(canvas:helder.engine.ui.Canvas, vertical:Bool, overlay:Bool, dark:Bool, scale:Float, track:Null<Array<Float>>, thumb:Array<Float>,
			pressed:Bool, alpha:Float):Void {
		if (alpha <= 0) return;
		if (alpha < 1) canvas.pushOpacity(alpha);

		inline function snap(v:Float):Float
			return scale > 0 ? Math.round(v * scale) / scale : v;

		var px1 = scale > 0 ? 1.0 / scale : 1.0;
		var showArrows = false;
		var tx = 0.0, ty = 0.0, tw = 0.0, th = 0.0;

		if (track != null) {
			tx = snap(track[0]);
			ty = snap(track[1]);
			tw = snap(track[0] + track[2]) - tx;
			th = snap(track[1] + track[3]) - ty;
			var trackBg:Color = dark ? (pressed ? DARK_TRACK_HOVER : DARK_TRACK) : (pressed ? LIGHT_TRACK_HOVER : LIGHT_TRACK);
			var borderCol:Color = dark ? DARK_BORDER : LIGHT_BORDER;
			canvas.rect(tx, ty, tw, th, 0, trackBg, 0, 0);
			if (vertical) {
				canvas.rect(tx, ty, px1, th, 0, borderCol, 0, 0);
				showArrows = th >= ARROW_ZONE * 3.5;
			} else {
				canvas.rect(tx, ty, tw, px1, 0, borderCol, 0, 0);
				showArrows = tw >= ARROW_ZONE * 3.5;
			}
			if (showArrows) {
				var arrowCol:Color = dark ? (pressed ? DARK_ARROW_ACTIVE : DARK_ARROW) : (pressed ? LIGHT_ARROW_ACTIVE : LIGHT_ARROW);
				if (vertical) {
					drawArrow(canvas, tx + tw * 0.5, ty + ARROW_ZONE * 0.5, 0, arrowCol, scale);
					drawArrow(canvas, tx + tw * 0.5, ty + th - ARROW_ZONE * 0.5, 1, arrowCol, scale);
				} else {
					drawArrow(canvas, tx + ARROW_ZONE * 0.5, ty + th * 0.5, 2, arrowCol, scale);
					drawArrow(canvas, tx + tw - ARROW_ZONE * 0.5, ty + th * 0.5, 3, arrowCol, scale);
				}
			}
		}

		// Center the capsule thumb cleanly inside the 14px gutter, inset past arrow zones when present
		var thick = pressed ? THUMB_ACTIVE : THUMB_REST;
		var ax:Float, ay:Float, aw:Float, ah:Float;
		if (vertical) {
			var cx = track != null ? tx + (tw - thick) * 0.5 : thumb[0];
			var y0 = thumb[1], y1 = thumb[1] + thumb[3];
			if (showArrows) {
				var minY = ty + ARROW_ZONE;
				var maxY = ty + th - ARROW_ZONE;
				if (maxY > minY + 12) {
					var trackLen = Math.max(1.0, th);
					var frac0 = (y0 - ty) / trackLen;
					var frac1 = (y1 - ty) / trackLen;
					var avail = maxY - minY;
					y0 = minY + frac0 * avail;
					y1 = minY + frac1 * avail;
					if (y1 - y0 < 18) {
						var mid = (y0 + y1) * 0.5;
						y0 = Math.max(minY, Math.min(maxY - 18, mid - 9));
						y1 = Math.min(maxY, y0 + 18);
					}
				}
			}
			ax = snap(cx);
			ay = snap(y0);
			aw = Math.max(px1, snap(cx + thick) - ax);
			ah = Math.max(px1, snap(y1) - ay);
		} else {
			var cy = track != null ? ty + (th - thick) * 0.5 : thumb[1];
			var x0 = thumb[0], x1 = thumb[0] + thumb[2];
			if (showArrows) {
				var minX = tx + ARROW_ZONE;
				var maxX = tx + tw - ARROW_ZONE;
				if (maxX > minX + 12) {
					var trackLen = Math.max(1.0, tw);
					var frac0 = (x0 - tx) / trackLen;
					var frac1 = (x1 - tx) / trackLen;
					var avail = maxX - minX;
					x0 = minX + frac0 * avail;
					x1 = minX + frac1 * avail;
					if (x1 - x0 < 18) {
						var mid = (x0 + x1) * 0.5;
						x0 = Math.max(minX, Math.min(maxX - 18, mid - 9));
						x1 = Math.min(maxX, x0 + 18);
					}
				}
			}
			ax = snap(x0);
			ay = snap(cy);
			aw = Math.max(px1, snap(x1) - ax);
			ah = Math.max(px1, snap(cy + thick) - ay);
		}

		var thumbCol:Color = dark ? (pressed ? DARK_THUMB_ACTIVE : DARK_THUMB) : (pressed ? LIGHT_THUMB_ACTIVE : LIGHT_THUMB);
		canvas.rect(ax, ay, aw, ah, thick * 0.5, thumbCol, 0, 0);

		if (alpha < 1) canvas.popOpacity();
	}

	// Crisp 4-row pixel-snapped Fluent triangle (dir: 0=up, 1=down, 2=left, 3=right)
	static function drawArrow(canvas:helder.engine.ui.Canvas, cx:Float, cy:Float, dir:Int, color:Color, scale:Float):Void {
		var s = scale > 0 ? scale : 1.0;
		var step = 1.0 / s;
		var rows:Int = Std.int(Math.max(3, Math.round(3.5 * s)));
		var half = rows * 0.5;
		if (dir == 0 || dir == 1) {
			var yBase = Math.round((cy - half * step) * s) / s;
			for (i in 0...rows) {
				var span = dir == 0 ? (2 * i + 1) : (2 * (rows - 1 - i) + 1);
				var w = span * step;
				var x = Math.round((cx - w * 0.5) * s) / s;
				canvas.rect(x, yBase + i * step, w, step, 0, color, 0, 0);
			}
		} else {
			var xBase = Math.round((cx - half * step) * s) / s;
			for (i in 0...rows) {
				var span = dir == 2 ? (2 * i + 1) : (2 * (rows - 1 - i) + 1);
				var h = span * step;
				var y = Math.round((cy - h * 0.5) * s) / s;
				canvas.rect(xBase + i * step, y, step, h, 0, color, 0, 0);
			}
		}
	}
}
