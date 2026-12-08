package helder.engine.ui.scroll;

// Where they scroll: the scrollers under a point (innermost first), a clock
// and its steps, frames asked for, and how a trackpad's gestures go
interface ScrollHost {
	// a trackpad's gestures as macOS's views take them (Trackpad), and as GTK's kinetic scrolling does
	var elastic:Bool;
	var kinetic:Bool;
	function scrollersAt(x:Float, y:Float):Array<Scroller>;
	function animate(step:Float->Bool):Void;
	function clock():Float;
	function requestFrame():Void;
	// a drag's or a glide's move by dx, dy at x, y (the scroll's way): the
	// nearest scroller there that can move that way scrolled (else the
	// last), and what it could not scroll, past its end (null: none there)
	function dragScroll(x:Float, y:Float, dx:Float, dy:Float):Null<{scroller:Scroller, overX:Float, overY:Float}>;
}
