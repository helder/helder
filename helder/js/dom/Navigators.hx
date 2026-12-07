package helder.js.dom;

import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// navigator as a script sees it: language and languages the user's
// (helder.web.Navigator, a screen's own while it is current), userAgent,
// platform and onLine; Clipboards adds clipboard, ServiceWorkers adds serviceWorker
@:access(helder.js.Builtins)
class Navigators {
	public static function setup() {
		var nav = iface("Navigator", null);
		attr(nav, "userAgent", t -> "Mozilla/5.0 (helder)");
		attr(nav, "language", t -> helder.web.Navigator.language.peek());
		attr(nav, "languages", t -> array(cast helder.web.Navigator.languages()));
		attr(nav, "platform", t -> "");
		attr(nav, "onLine", t -> true);
		op(nav, "sendBeacon", 1, (t, a) -> {
			self(t, Navigator);
			var raw = str(a[0]);
			var base = Dom.document != null ? helder.core.url.Url.parse(Dom.document.url) : null;
			var parsed = helder.core.url.Url.parse(raw, base);
			if (parsed == null) error("TypeError", "Failed to execute 'sendBeacon' on 'Navigator': Invalid URL");
			if (parsed.scheme != "http" && parsed.scheme != "https")
				error("TypeError", "Failed to execute 'sendBeacon' on 'Navigator': Beacons are only supported over HTTP(S).");
			var fetchFn = Builtins.globals.get("fetch");
			if (fetchFn != null) {
				try {
					var init = new helder.js.Values.JsObject(Builtins.ObjectProto);
					init.setOwn("method", "POST");
					init.setOwn("keepalive", true);
					if (a.length > 1 && a[1] != null && a[1] != undef()) init.setOwn("body", a[1]);
					var p = call(fetchFn, undef(), [parsed.href(), init]);
					if (Std.isOfType(p, helder.js.Values.JsObject)) {
						var catchFn = getNamed(p, "catch");
						if (isCallable(catchFn)) call(catchFn, p, [Builtins.nativeFunction("", 0, (_, _, _) -> undef())]);
					}
				} catch (_:Dynamic) {}
			}
			return true;
		});
		Builtins.globals.set("navigator", new JsDom(nav, new Navigator()));
	}
}

// (navigator's: no state)
class Navigator {
	public function new() {}
}
