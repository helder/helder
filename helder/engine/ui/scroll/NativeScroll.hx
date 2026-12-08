package helder.engine.ui.scroll;

// A platform's own scroll views driving the page's scrollers (the
// browser's: web.Scroll; iOS's UIScrollViews: apple.IosScroll): kept in
// step after each frame (update), their scrolls taken (poll), let go
// (dispose). make picks the target's when compiled, so only its code links.
interface NativeScroll {
	function update():Void;
	function poll():Void;
	function dispose():Void;
}
