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

@:hxmc.unsafe(gc)
class NativeScrolls {
	// the window's (null: none, the page scrolling itself)
	public static function make(window:helder.app.os.Window, page:helder.engine.ui.Page):Null<NativeScroll> {
		#if helder.headless
		return null;
		#elseif (helder.os == "web")
		return new helder.platform.web.Scroll(window.surface.handle.toI64().toInt(), page);
		#elseif (helder.os == "ios")
		return new helder.platform.apple.IosScroll(window, page);
		#elseif !helder.os
		if (hxmc.Platform.os() == 3) return new helder.platform.web.Scroll(window.surface.handle.toI64().toInt(), page);
		if (hxmc.Platform.apple() >= 1) return new helder.platform.apple.IosScroll(window, page);
		return null;
		#else
		return null;
		#end
	}
}
