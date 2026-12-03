package helder.app.ui;

import helder.engine.ui.scroll.NativeScroll;

// A window's own scroll views for its page (NativeScroll: the browser's,
// iOS's), picked for the target when compiled, so only its code links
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
