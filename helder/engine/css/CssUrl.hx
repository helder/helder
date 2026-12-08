package helder.engine.css;

using StringTools;

// A URL reference resolved against a base (RFC 3986 §5.2): what @import,
// <link href> and url() need. Nothing is fetched here.
class CssUrl {
	public static function resolve(base:Null<String>, ref:String):String {
		if (base == null || base == "" || scheme(ref) != null) return ref;
		var b = parts(base);
		if (ref.startsWith("//")) return b.scheme + ":" + ref;
		if (ref == "") return base.split("#")[0];
		if (ref.startsWith("#")) return base.split("#")[0] + ref;
		var r = parts(ref);
		var path = if (ref.startsWith("/")) r.path else if (r.path == "") b.path else {
			var dir = b.path.lastIndexOf("/");
			(dir < 0 ? (b.authority != null ? "/" : "") : b.path.substr(0, dir + 1)) + r.path;
		}
		var query = r.path == "" && r.query == null ? b.query : r.query;
		return (b.scheme != null ? b.scheme + ":" : "") + (b.authority != null ? "//" + b.authority : "") + dots(path) + (query != null ? "?" + query : "")
			+ (r.fragment != null ? "#" + r.fragment : "");
	}

	// (a letter, then letters, digits, +, . or -, then a colon)
	static function scheme(s:String):Null<String> {
		inline function letter(c:Int)
			return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code;
		if (s.length == 0 || !letter(StringTools.fastCodeAt(s, 0))) return null;
		var i = 1;
		while (i < s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == ":".code) return s.substr(0, i);
			if (!letter(c) && !(c >= "0".code && c <= "9".code) && c != "+".code && c != ".".code && c != "-".code) return null;
			i++;
		}
		return null;
	}

	static function parts(s:String):UrlParts {
		var fragment = null, query = null;
		var hash = s.indexOf("#");
		if (hash >= 0) {
			fragment = s.substr(hash + 1);
			s = s.substr(0, hash);
		}
		var q = s.indexOf("?");
		if (q >= 0) {
			query = s.substr(q + 1);
			s = s.substr(0, q);
		}
		var sc = scheme(s);
		if (sc != null) s = s.substr(sc.length + 1);
		var authority = null;
		if (s.startsWith("//")) {
			var end = s.indexOf("/", 2);
			authority = end < 0 ? s.substr(2) : s.substring(2, end);
			s = end < 0 ? "" : s.substr(end);
		}
		return {scheme: sc, authority: authority, path: s, query: query, fragment: fragment};
	}

	// (dot segments removed, §5.2.4)
	static function dots(path:String):String {
		var out = [];
		var segs = path.split("/");
		for (k in 0...segs.length) {
			var s = segs[k];
			if (s == ".") {
				if (k == segs.length - 1) out.push("");
			} else if (s == "..") {
				if (out.length > 1) out.pop();
				if (k == segs.length - 1) out.push("");
			} else out.push(s);
		}
		return out.join("/");
	}
}

@:structInit
private class UrlParts {
	public var scheme:Null<String>;
	public var authority:Null<String>;
	public var path:String;
	public var query:Null<String>;
	public var fragment:Null<String>;
}
