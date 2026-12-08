package engine;

using StringTools;

// Site isolation key extraction (scheme + "://" + eTLD+1) and address bar URL normalization.
@:typescript
class SiteKey {
	static final MULTI_SUFFIXES = [for (s in helder.core.Embed.words([
		// UK
		"co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "ltd.uk", "plc.uk",
		// Australia & New Zealand
		"com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au", "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz",
		// Japan & Korea
		"co.jp", "or.jp", "ne.jp", "ac.jp", "go.jp", "ed.jp", "gr.jp", "co.kr", "or.kr", "ne.kr", "go.kr", "ac.kr",
		// China, Taiwan, Hong Kong, Singapore
		"com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "com.tw", "org.tw", "net.tw", "edu.tw", "gov.tw", "com.hk",
		"org.hk", "net.hk", "edu.hk", "gov.hk", "com.sg", "org.sg", "net.sg", "edu.sg", "gov.sg",
		// India, South Africa, Middle East
		"co.in", "net.in", "org.in", "gov.in", "ac.in", "co.za", "org.za", "net.za", "gov.za", "co.il", "org.il", "ac.il",
		"gov.il",
		// Americas
		"com.br", "net.br", "org.br", "gov.br", "edu.br", "com.mx", "org.mx", "gob.mx", "edu.mx", "com.ar", "org.ar",
		"gob.ar", "com.co", "com.pe",
		// Europe
		"com.tr", "org.tr", "gov.tr", "com.ua", "org.ua", "net.ua", "com.pl", "net.pl", "org.pl", "com.es", "nom.es",
		"org.es", "co.id", "or.id", "com.my", "com.ph", "com.vn", "co.th",
		// Common multi-tenant hosting suffixes
		"github.io", "gitlab.io", "pages.dev", "vercel.app", "netlify.app", "herokuapp.com", "appspot.com", "cloudfront.net",
		"web.app", "firebaseapp.com", "fly.dev", "onrender.com"
	])) s => true];

	// Computes the site isolation key for a URL:
	// - "about:blank" for about:blank
	// - "file:" for file: URLs
	// - "opaque:data" / "opaque:..." for opaque/invalid URLs
	// - "<scheme>://<eTLD+1>" (or "<scheme>://<ip>" / "<scheme>://localhost") for http(s)/ws(s)
	public static function ofUrl(url:String):String {
		if (url == null) return "opaque:invalid";
		var s = url.trim();
		if (s == "") return "about:blank";
		var lower = s.toLowerCase();
		if (lower.startsWith("view-source:")) return ofUrl(s.substr(12));
		if (lower == "about:blank") return "about:blank";
		if (lower.startsWith("about:")) return "opaque:" + lower;
		if (lower.startsWith("data:")) return "opaque:data";
		if (lower.startsWith("blob:")) return "opaque:blob";
		if (lower.startsWith("javascript:")) return "opaque:js";
		if (lower.startsWith("file:")) return "file:";

		var sep = s.indexOf("://");
		if (sep <= 0) return "opaque:invalid";
		var scheme = s.substr(0, sep).toLowerCase();
		if (!isValidScheme(scheme)) return "opaque:invalid";

		var host = extractHost(s, sep + 3);
		if (host == null || host == "") return "opaque:invalid";
		var h = host.toLowerCase();
		while (h.endsWith(".")) h = h.substr(0, h.length - 1);
		if (h == "") return "opaque:invalid";

		if (h == "localhost" || isIpv4(h) || isIpv6(h)) {
			return scheme + "://" + h;
		}
		return scheme + "://" + registrableDomain(h);
	}

	// Extracts lowercase host (without port) from an http(s) URL, or null if not applicable.
	public static function hostOf(url:String):Null<String> {
		if (url == null) return null;
		var s = url.trim();
		var sep = s.indexOf("://");
		if (sep <= 0) return null;
		var host = extractHost(s, sep + 3);
		if (host == null || host == "") return null;
		return host.toLowerCase();
	}

	// Normalizes user input from the address bar into a navigable URL.
	@:typescript public static function normalizeAddress(raw:String):String {
		if (raw == null) return "about:blank";
		var s = raw.trim();
		if (s == "") return "about:blank";
		var lower = s.toLowerCase();
		if (lower.startsWith("view-source:")) return "view-source:" + normalizeAddress(s.substr(12));
		if (lower == "about:blank" || lower.startsWith("about:")) return s;
		if (lower.startsWith("http://") || lower.startsWith("https://") || lower.startsWith("file://") || lower.startsWith("data:")) {
			return s;
		}

		// A path is a local file, never a search: it would be sent to the search engine
		if (~/^(\/|\.\.?[\/\\]|[a-z]:[\/\\])/i.match(s)) return fileUrl(s);

		// Contains whitespace -> treat as search query
		if (~/\s/.match(s)) {
			return searchUrl(s);
		}

		// Localhost or IP address (with optional :port and /path) -> default to http://
		if (looksLocalOrIp(s)) {
			return "http://" + s;
		}

		// Bare domain (contains a dot and looks like host[:port][/path]) -> default to https://
		if (looksLikeDomain(s)) {
			return "https://" + s;
		}

		return searchUrl(s);
	}

	// A program argument: a file that exists is opened, anything else is an address.
	@:typescript public static function argument(raw:String):String {
		var isFile = try sys.FileSystem.exists(raw) && !sys.FileSystem.isDirectory(raw) catch (_:Dynamic) false;
		return isFile ? fileUrl(raw) : raw;
	}

	static function fileUrl(path:String):String {
		var full = haxe.io.Path.normalize(sys.FileSystem.absolutePath(path));
		return (full.startsWith("/") ? "file://" : "file:///") + full.split("/").map(StringTools.urlEncode).join("/").replace("%3A", ":");
	}

	static function searchUrl(query:String):String {
		return "https://duckduckgo.com/?q=" + StringTools.urlEncode(query);
	}

	static function extractHost(url:String, start:Int):Null<String> {
		var end = url.length;
		for (i in start...url.length) {
			var c = url.charCodeAt(i);
			if (c == '/'.code || c == '?'.code || c == '#'.code) {
				end = i;
				break;
			}
		}
		var authority = url.substr(start, end - start);
		if (authority == "") return null;
		var at = authority.lastIndexOf("@");
		if (at >= 0) authority = authority.substr(at + 1);
		if (authority == "") return null;

		// IPv6 literal: [::1] or [::1]:8080
		if (authority.startsWith("[")) {
			var close = authority.indexOf("]");
			if (close < 0) return null;
			return authority.substr(0, close + 1);
		}
		var colon = authority.lastIndexOf(":");
		return colon >= 0 ? authority.substr(0, colon) : authority;
	}

	static function registrableDomain(host:String):String {
		var parts = host.split(".");
		if (parts.length <= 2) return host;
		var last2 = parts[parts.length - 2] + "." + parts[parts.length - 1];
		if (MULTI_SUFFIXES.exists(last2)) {
			if (parts.length >= 3) {
				return parts[parts.length - 3] + "." + last2;
			}
			return host;
		}
		return last2;
	}

	static function isValidScheme(scheme:String):Bool {
		if (scheme.length == 0) return false;
		for (i in 0...scheme.length) {
			var c = scheme.charCodeAt(i);
			var alpha = (c >= 'a'.code && c <= 'z'.code);
			var digit = (c >= '0'.code && c <= '9'.code);
			var extra = (c == '+'.code || c == '-'.code || c == '.'.code);
			if (i == 0 && !alpha) return false;
			if (!alpha && !digit && !extra) return false;
		}
		return true;
	}

	static function isIpv4(host:String):Bool {
		var parts = host.split(".");
		if (parts.length != 4) return false;
		for (p in parts) {
			if (p.length == 0 || p.length > 3) return false;
			for (i in 0...p.length) {
				var c = p.charCodeAt(i);
				if (c < '0'.code || c > '9'.code) return false;
			}
			var n = Std.parseInt(p);
			if (n == null || n < 0 || n > 255) return false;
		}
		return true;
	}

	static function isIpv6(host:String):Bool {
		return host.startsWith("[") && host.endsWith("]") && host.indexOf(":") >= 0;
	}

	static function looksLocalOrIp(s:String):Bool {
		var slash = s.indexOf("/");
		var q = s.indexOf("?");
		var cut = slash < 0 ? q : (q >= 0 && q < slash ? q : slash);
		var auth = cut < 0 ? s : s.substr(0, cut);
		if (auth.startsWith("[")) {
			var close = auth.indexOf("]");
			return close > 1 && auth.substr(0, close + 1).indexOf(":") >= 0;
		}
		var colon = auth.lastIndexOf(":");
		var host = (colon >= 0 ? auth.substr(0, colon) : auth).toLowerCase();
		if (host == "localhost" || host.endsWith(".localhost")) return true;
		return isIpv4(host);
	}

	static function looksLikeDomain(s:String):Bool {
		var slash = s.indexOf("/");
		var q = s.indexOf("?");
		var cut = slash < 0 ? q : (q >= 0 && q < slash ? q : slash);
		var auth = cut < 0 ? s : s.substr(0, cut);
		var colon = auth.lastIndexOf(":");
		var host = colon >= 0 ? auth.substr(0, colon) : auth;
		if (colon >= 0) {
			var portStr = auth.substr(colon + 1);
			if (portStr.length == 0 || Std.parseInt(portStr) == null) return false;
		}
		var dot = host.indexOf(".");
		if (dot <= 0 || dot == host.length - 1) return false;
		if (host.indexOf("..") >= 0) return false;
		for (i in 0...host.length) {
			var c = host.charCodeAt(i);
			var ok = (c >= 'a'.code && c <= 'z'.code)
				|| (c >= 'A'.code && c <= 'Z'.code)
				|| (c >= '0'.code && c <= '9'.code)
				|| c == '-'.code
				|| c == '.'.code;
			if (!ok) return false;
		}
		return true;
	}
}
