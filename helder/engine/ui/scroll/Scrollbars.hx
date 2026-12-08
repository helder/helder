package helder.engine.ui.scroll;

// A scroller's scrollbars as main's Ui placed them (Scrolling's track,
// thumb and gutter), for a box at x, y of w by h showing content of ew by
// eh: along each axis it overflows a track inset from the box's edges (the
// other axis's bar, if any, taking the corner), the thumb on it as long as
// the view is of the content (MIN at least) where the offset puts it, and
// the gutter, the track's whole width across, taking the pointer. A
// platform's art gives the sizes (ScrollbarArt: macOS's overlay scroller's).
class Scrollbars {
	public static inline var SIZE = 6.0;
	public static inline var INSET = 2.0;
	public static inline var MIN = 20.0;

	// the thumb's thickness, its inset from the box's edge and the track's ends, the gutter's width
	public static function size(art:Null<ScrollbarArt>):Float
		return art != null ? art.metrics(true)[1] : SIZE;

	public static function inset(art:Null<ScrollbarArt>):Float
		return art != null ? art.metrics(true)[2] : INSET;

	public static function gutter(art:Null<ScrollbarArt>):Float
		return art != null ? art.metrics(true)[0] : SIZE + 2 * INSET + 1;

	// whether it overflows along an axis (horizontal: x)
	public static inline function overflows(horizontal:Bool, w:Float, h:Float, ew:Float, eh:Float):Bool
		return horizontal ? ew > w + 0.5 : eh > h + 0.5;

	// the track along an axis: [its start along it, its length, its place across]
	public static function track(art:Null<ScrollbarArt>, horizontal:Bool, x:Float, y:Float, w:Float, h:Float, ew:Float, eh:Float):Array<Float> {
		var i = inset(art), b = size(art), corner = overflows(!horizontal, w, h, ew, eh) ? b + i : 0;
		return horizontal ? [x + i, w - 2 * i - corner, y + h - i - b] : [y + i, h - 2 * i - corner, x + w - i - b];
	}

	// the thumb's length on a track of that length, for a view of content
	public static inline function length(track:Float, view:Float, content:Float):Float
		return Math.min(track, Math.max(MIN, track * view / content));

	// the thumb's start along the track at an offset of max
	public static inline function start(t:Array<Float>, len:Float, offset:Float, max:Float):Float
		return t[0] + (t[1] - len) * (max > 0 ? Math.max(0, Math.min(1, offset / max)) : 0);
}
