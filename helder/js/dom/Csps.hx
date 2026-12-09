package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.Policies;

// The requests a script makes, checked against the policies of the document
// it runs in (Content Security Policy's request check, §4.1.2)
class Csps {
	public static function blocks(destination:String, url:String):Bool {
		var doc = Dom.here();
		return doc != null && Policies.request(doc, null, destination, url);
	}

	public static function install() {
		helder.web.xhr.XMLHttpRequest.blocked = (url:Url) -> blocks("", url.href());
	}
}
