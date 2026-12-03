package helder.platform.apple;

import helder.platform.apple.objc.*;
import helder.web.Preferences.PreferenceValues;

@:hxmc.unsafe(gc)
class Settings {
	public static function mac(v:PreferenceValues) {
		helder.core.async.OsThread.run(() -> {
			var pool = Runtime.objc_autoreleasePoolPush();
			var w = Msg.id(ObjC.cls("NSWorkspace"), ObjC.sel("sharedWorkspace"));
			v.reducedMotion = Msg.b(w, ObjC.sel("accessibilityDisplayShouldReduceMotion"));
			v.reducedTransparency = Msg.b(w, ObjC.sel("accessibilityDisplayShouldReduceTransparency"));
			v.contrast = Msg.b(w, ObjC.sel("accessibilityDisplayShouldIncreaseContrast")) ? More : Normal;
			v.invertedColors = Msg.b(w, ObjC.sel("accessibilityDisplayShouldInvertColors"));
			Runtime.objc_autoreleasePoolPop(pool);
		});
	}

	// (UIKit's: the main thread's, OsThread)
	public static function ios(v:PreferenceValues)
		helder.core.async.OsThread.run(() -> iosNow(v));

	static function iosNow(v:PreferenceValues) {
		var pool = Runtime.objc_autoreleasePoolPush();
		var controller = helder.platform.apple.IosWindow.controllerNow();
		var traits = Msg.id(controller, ObjC.sel("traitCollection"));
		if (!traits.isNull()) v.dark = Msg.i(traits, ObjC.sel("userInterfaceStyle")) == 2;
		var app = Msg.id(ObjC.cls("UIApplication"), ObjC.sel("sharedApplication"));
		var category = Msg.id(app, ObjC.sel("preferredContentSizeCategory"));
		// Use the application's category outside UIKit's own trait callbacks.
		var sizes = Msg.idPtr(ObjC.cls("UITraitCollection"), ObjC.sel("traitCollectionWithPreferredContentSizeCategory:"), category);
		v.textScale = Msg.fFloatPtr(Msg.id(ObjC.cls("UIFontMetrics"), ObjC.sel("defaultMetrics")),
			ObjC.sel("scaledValueForValue:compatibleWithTraitCollection:"), 17, sizes) / 17;
		v.reducedMotion = Accessibility.UIAccessibilityIsReduceMotionEnabled();
		v.reducedTransparency = Accessibility.UIAccessibilityIsReduceTransparencyEnabled();
		v.contrast = Accessibility.UIAccessibilityDarkerSystemColorsEnabled() ? More : Normal;
		v.invertedColors = Accessibility.UIAccessibilityIsInvertColorsEnabled();
		Runtime.objc_autoreleasePoolPop(pool);
	}
}

@:hxmc.c @:hxmc.framework("UIKit")
private extern class Accessibility {
	static function UIAccessibilityIsReduceMotionEnabled():Bool;
	static function UIAccessibilityIsReduceTransparencyEnabled():Bool;
	static function UIAccessibilityDarkerSystemColorsEnabled():Bool;
	static function UIAccessibilityIsInvertColorsEnabled():Bool;
}
