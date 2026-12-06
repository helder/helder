package helder.web.host;

import haxe.io.Bytes;
import helder.engine.css.CssUrl;
import helder.web.async.http.Client;

using StringTools;

typedef Loaded = {bytes:Bytes, charset:Null<String>, url:String};

// What a page names by URL, over HTTP or from a file
class Remote {
	public static function is(url:String):Bool
		return url.startsWith("http://") || url.startsWith("https://") || url.startsWith("file://");

	// null: not there (a document's error page is one where errors is set)
	@:coroutine public static function load(url:String, kind:String, errors = false):Null<Loaded> {
		if (url.startsWith("file://")) return {bytes: sys.io.File.getBytes(path(url)), charset: null, url: url};
		var at = url;
		for (_ in 0...10) {
			var r = Client.request(at, {kind: kind, followRedirects: false});
			var to = r.header("location");
			if (r.status >= 300 && r.status < 400 && to != null) {
				at = CssUrl.resolve(at, to);
				// (a server never sends a page to this machine's files)
				if (at.startsWith("file:")) return null;
				continue;
			}
			if (r.status >= 400 && (!errors || r.body.length == 0)) return null;
			var c = ~/charset\s*=\s*"?([^\s;"]+)/i;
			return {bytes: r.body, charset: c.match(r.header("content-type") ?? "") ? c.matched(1).toLowerCase() : null, url: at};
		}
		return null;
	}

	public static function path(url:String):String {
		var p = url.substr(7).split("#")[0].split("?")[0].urlDecode();
		// (file:///C:/...)
		return ~/^\/[a-z]:/i.match(p) ? p.substr(1) : p;
	}
}
