package engine;

import haxe.io.Bytes;

using StringTools;

// What a page's document is asked for with: who asked, and what a form sent
@:structInit
class Navigation {
	// the URL of the document whose link, script or form it is (null: the user's own, typed or a bookmark)
	public var initiator:Null<String> = null;
	public var user = true;
	// in a frame of another site's page
	public var embedded = false;
	// (null: a GET)
	public var body:Null<Bytes> = null;
	public var contentType = "";
	// its document, where one process asked for it and a redirect made it another's
	public var answer:Null<NetworkService.NetResponse> = null;

	// Fetch's "serializing a request origin": null once a redirect left the origin it went to for a third
	public function origin(tainted:Bool):String {
		var own = initiator == null ? "" : SiteStore.originOf(initiator);
		return tainted || !own.startsWith("http") ? "null" : own;
	}

	// strict-origin-when-cross-origin, what a page without a policy of its own has
	public function referrer(url:String):String {
		if (initiator == null) return "";
		var own = SiteStore.originOf(initiator);
		if (!own.startsWith("http") || own.startsWith("https:") && !url.toLowerCase().startsWith("https:")) return "";
		if (own != SiteStore.originOf(url)) return own + "/";
		var rest = initiator.split("#")[0].substr(initiator.indexOf("://") + 3), cut = ~/[\/?]/;
		return own + (cut.match(rest) ? (cut.matched(0) == "?" ? "/" : "") + rest.substr(cut.matchedPos().pos) : "/");
	}

	// another site's: SameSite cookies stay home
	public function foreign(url:String):Bool
		return embedded || initiator != null && SiteKey.ofUrl(initiator) != SiteKey.ofUrl(url);
}
