package helder.web.host;

using StringTools;

// A @font-face src's files by their names: those there is no reader for, the best of the others
class FontUrl {
	public static function skipped(url:String):Bool {
		var low = url.trim().toLowerCase();
		return low.indexOf("#iefix") >= 0 || unread(path(low));
	}

	// 4 for woff2 down to 1 for otf; 0: skipped, inline, or its name doesn't say
	public static function rank(url:String):Int {
		var low = url.trim().toLowerCase();
		if (low.startsWith("data:") || low.startsWith("blob:") || low.indexOf("#iefix") >= 0) return 0;
		var p = path(low);
		return p.endsWith(".woff2") ? 4 : p.endsWith(".woff") ? 3 : p.endsWith(".ttf") ? 2 : p.endsWith(".otf") ? 1 : 0;
	}

	static function path(url:String):String
		return url.split("#")[0].split("?")[0];

	static function unread(path:String):Bool
		return path.endsWith(".eot") || path.endsWith(".svg") || path.endsWith(".svgz");
}
