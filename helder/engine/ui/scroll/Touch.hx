package helder.engine.ui.scroll;

// The target's touch scrolling, picked when compiled (only its code linked):
// Android's fling and its stretch past an end (helder.platform.android.Fling,
// android.Stretch), elsewhere helder's glide (helder.core.input.Glide)
class Touch {
	public static function make(host:ScrollHost):TouchScroll {
		#if (helder.os == "android")
		return new TouchScroll(host, new helder.platform.android.Fling(), new helder.platform.android.Stretch(host));
		#elseif !helder.os
		if (hxmc.Platform.target() >= 9) return new TouchScroll(host, new helder.platform.android.Fling(), new helder.platform.android.Stretch(host));
		return new TouchScroll(host, new helder.core.input.Glide());
		#else
		return new TouchScroll(host, new helder.core.input.Glide());
		#end
	}
}
