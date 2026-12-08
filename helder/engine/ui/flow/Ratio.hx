package helder.engine.ui.flow;

import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxStyle;

// A box's preferred aspect ratio (CSS Sizing 4 §5): aspect-ratio's, or a
// replaced element's natural one where it says auto. Sizes go through it
// as content sizes; the ratio is the border box's when box-sizing says so,
// unless it is the natural one, which is always the content box's.
class Ratio {
	// (NaN: none)
	public static function of(box:Box):Float {
		var s = box.style.model();
		if (!s.ratioAuto) return s.ratio;
		var n = natural(box);
		return !Math.isNaN(n) ? n : s.ratio;
	}

	// A content height from a content width (NaN: no ratio, or no width).
	public static function height(box:Box, w:Float, bpx:Float, bpy:Float):Float {
		var r = of(box);
		if (Math.isNaN(r) || Math.isNaN(w)) return Math.NaN;
		return border(box) ? Math.max(0, (w + bpx) / r - bpy) : w / r;
	}

	// A content width from a content height.
	public static function width(box:Box, h:Float, bpx:Float, bpy:Float):Float {
		var r = of(box);
		if (Math.isNaN(r) || Math.isNaN(h)) return Math.NaN;
		return border(box) ? Math.max(0, (h + bpy) * r - bpx) : h * r;
	}

	// An image whose file hasn't come (a 1 by 1 placeholder without pixels): no natural size, no ratio yet.
	public static inline function unsized(b:helder.core.Bitmap):Bool
		return b.pixels.length == 0 && b.width == 1 && b.height == 1;

	static function natural(box:Box):Float {
		// (size containment: none, Contain 2 §3.1)
		if (box.kind != BlockReplaced && box.kind != InlineReplaced || box.image == null && box.svg == null && box.content == null || sizeContained(box)) return Math.NaN;
		if (box.content != null) return box.content.width > 0 && box.content.height > 0 ? box.content.width / box.content.height : Math.NaN;
		if (box.image == null) return box.svg.ratio;
		if (unsized(box.image)) return Math.NaN;
		var w = box.image.width, h = box.image.height;
		return w > 0 && h > 0 ? w / h : Math.NaN;
	}

	// Replaced inlines are atomic even when their computed display is inline flow.
	public static function sizeContained(box:Box):Bool {
		var s = box.style;
		return s.containment.has(Size) || box.kind == InlineReplaced && !s.anonymous && s.inner == BoxStyle.FLOW
			&& s.css?.containment(true).has(Size) == true;
	}

	static function border(box:Box):Bool {
		var s = box.style.model();
		return s.borderBox && (!s.ratioAuto || Math.isNaN(natural(box)));
	}
}
