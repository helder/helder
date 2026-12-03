package helder.web;


import helder.web.intl.*;
import helder.core.graph.Graph;
import helder.core.graph.Read;
import helder.core.graph.Signal;

#if (target.name == "hxmc")
import hxmc.Platform;
#end

// navigator.language and navigator.languages: the user's preferred
// languages, the first one reactive (a languagechange read again).
@:typescript
class Navigator {
	@:typescript public static var language(get, never):Read<String>;
	static var tag:Null<Signal<String>>;
	static var known:Array<String>;
	// (the current screen's language over the device's: helder.engine.ui.ScreenContext sets it, a scenario's locale)
	@:noCompletion public static var screen:Null<String> = null;

	static function get_language():Read<String> {
		var s = screen;
		if (s != null) return (new helder.core.graph.Read.Const(s) : helder.core.graph.Read.Reader<String>);
		init();
		return tag;
	}

	// the user's preferred language tags, in order
	@:typescript public static function languages():Array<String> {
		var s = screen;
		if (s != null) return [s];
		init();
		return known.copy();
	}

	static function init() {
		if (tag != null) return;
		known = preferences();
		// (shared: the device's, the same in every screen's store, its watcher's writes seen by all)
		tag = Graph.signalOf(known[0], {shared: true});
		#if (target.name == "hxmc")
		#if (!helder.os || helder.os == "web")
		if (Platform.os() == Platform.WASI) {
			helder.platform.web.Locale.watch(refresh);
		} else
		#end
		#if !helder.headless
		if (!(Platform.os() == Platform.LINUX && Platform.target() < 2)) {
			Preferences.polled.push(refresh);
		}
		#else {} #end
		#elseif js
		js.Syntax.code("globalThis.addEventListener?.('languagechange', {0})", refresh);
		js.Syntax.code("globalThis.document?.addEventListener('visibilitychange', () => { if (!document.hidden) {0}(); })", refresh);
		#end
	}

	static function refresh() {
		known = preferences();
		if (tag.peek() == known[0]) return;
		tag(known[0]);
		Graph.flush();
	}

	static function preferences():Array<String> {
		var tags = [];
		#if (target.name == "hxmc")
		if (Platform.os() == Platform.WASI) {
			#if (!helder.os || helder.os == "web") tags = helder.platform.web.Locale.preferred(); #end
		} else if (Platform.os() == Platform.WINDOWS) {
			#if (!helder.os || helder.os == "windows") tags = helder.platform.windows.Locale.preferred(); #end
		} else if (Platform.os() == Platform.MACOS) {
			#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
			tags = helder.platform.apple.Locale.preferred();
			#end
		} else if (Platform.target() >= 9) {
			#if (!helder.os || helder.os == "android") tags = helder.platform.android.AndroidLocale.preferred(); #end
		} else {
			tags = LocaleFallback.preferred(Sys.getEnv);
		}
		#elseif js
		tags = js.Syntax.code("Array.from(globalThis.navigator?.languages ?? [])");
		#elseif sys
		tags = LocaleFallback.preferred(Sys.getEnv);
		#end
		return LocaleTag.preferred(tags);
	}

}
