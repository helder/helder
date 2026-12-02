package helder.engine.ui.scroll;

// What the scroll physics move (Trackpad, Glide): a scroller's offsets as
// shown (past its ends while stretched), how far it scrolls, the size of
// its view, whether it scrolls on an axis, and its offsets set. The page's
// viewport and scroll containers (Page), the compositor's copies of them
// (helder.engine.ui.layers.ScrollMirror).
interface Scroller {
	var scrollX(get, never):Float;
	var scrollY(get, never):Float;
	// how far it scrolls on an axis (0: not at all), its view's size on it
	function maxScroll(x:Bool):Float;
	function viewSize(x:Bool):Float;
	function scrollsOn(x:Bool):Bool;
	// its offsets set as they are (past its ends: stretched)
	function moved(x:Float, y:Float):Void;
}
