package helder.app.os;

import helder.web.Preferences;
#if (target.name == "hxmc")
import hxmc.Platform;
#end

@:typescript
enum abstract BarStyle(String) to String {
	// light text and icons, for a dark app
	var Light = "light";
	// dark ones, for a light app
	var Dark = "dark";
	// the system's appearance's (Settings.dark: light ones when dark)
	var Auto = "auto";
}

// A phone's status bar: its style and whether it shows (iOS's and
// Android's; nothing elsewhere). Android's navigation bar takes the style
// too. Window.immersive hides it as well.
@:typescript
class StatusBar {
	static var current = Auto;
	static var hide = false;
	static var following = false;

	@:typescript public static function style(s:BarStyle) {
		current = s;
		apply();
	}

	@:typescript public static function hidden(h:Bool) {
		hide = h;
		apply();
	}

	static function apply() {
		#if (target.name == "hxmc" && !helder.headless)
		#if (!helder.os || helder.os == "ios")
		if (Platform.apple() >= 1) {
			// (UIStatusBarStyle: default 0, the system's own Auto; lightContent 1; darkContent 3)
			@:privateAccess helder.platform.apple.IosWindow.statusBar(current == Light ? 1 : current == Dark ? 3 : 0, hide);
		}
		#end
		#if (!helder.os || helder.os == "android")
		if (Platform.target() >= 9) {
			if (current == Auto && !following) {
				following = true;
				helder.core.graph.Graph.root(_ -> helder.core.graph.Graph.effect(() -> Preferences.dark(), _ -> if (current == Auto) apply()));
			}
			helder.platform.android.AndroidStatusBar.set(current == Light || (current == Auto && Preferences.dark.peek()), hide);
		}
		#end
		#end
	}
}
