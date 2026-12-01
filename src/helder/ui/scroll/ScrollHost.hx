package helder.ui.scroll;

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
}
