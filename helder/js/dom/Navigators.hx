package helder.js.dom;

import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// navigator as a script sees it: language and languages the user's
// (helder.web.Navigator, a screen's own while it is current), userAgent,
// platform, onLine, and userActivation (HTML 6.4.4); Clipboards adds clipboard,
// ServiceWorkers adds serviceWorker.
@:access(helder.js.Builtins)
class Navigators {
	static var stickyActivation = false;
	static var transientExpiry = -1.0;

	// Transient activation duration per HTML §6.4.4 (5 seconds).
	static inline var TRANSIENT_DURATION = 5.0;

	public static function notifyUserActivation() {
		stickyActivation = true;
		transientExpiry = haxe.Timer.stamp() + TRANSIENT_DURATION;
	}

	public static function isUserActivationActive():Bool {
		return transientExpiry >= 0.0 && haxe.Timer.stamp() <= transientExpiry;
	}

	public static function consumeUserActivation():Bool {
		if (!isUserActivationActive()) return false;
		transientExpiry = -1.0;
		return true;
	}

	public static function resetUserActivation() {
		stickyActivation = false;
		transientExpiry = -1.0;
	}

	public static function setup() {
		var ua = iface("UserActivation", null);
		attr(ua, "hasBeenActive", t -> {
			self(t, UserActivationData);
			return stickyActivation;
		});
		attr(ua, "isActive", t -> {
			self(t, UserActivationData);
			return isUserActivationActive();
		});
		var uaObj = new JsDom(ua, new UserActivationData());

		var nav = iface("Navigator", null);
		attr(nav, "userAgent", t -> helder.web.UserAgent.text());
		attr(nav, "language", t -> helder.web.Navigator.language.peek());
		attr(nav, "languages", t -> array(cast helder.web.Navigator.languages()));
		attr(nav, "platform", t -> "");
		attr(nav, "onLine", t -> true);
		attr(nav, "userActivation", t -> {
			self(t, Navigator);
			return uaObj;
		});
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

class UserActivationData {
	public function new() {}
}
