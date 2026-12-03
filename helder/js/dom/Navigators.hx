package helder.js.dom;

import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// navigator as a script sees it: language and languages the user's
// (helder.web.Navigator, a screen's own while it is current), userAgent,
// platform and onLine; Clipboards adds clipboard
@:access(helder.js.Builtins)
class Navigators {
	public static function setup() {
		var nav = iface("Navigator", null);
		attr(nav, "userAgent", t -> "Mozilla/5.0 (helder)");
		attr(nav, "language", t -> helder.web.Navigator.language.peek());
		attr(nav, "languages", t -> array(cast helder.web.Navigator.languages()));
		attr(nav, "platform", t -> "");
		attr(nav, "onLine", t -> true);
		Builtins.globals.set("navigator", new JsDom(nav, new Navigator()));
	}
}

// (navigator's: no state)
class Navigator {
	public function new() {}
}
