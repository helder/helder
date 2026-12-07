package engine;

using StringTools;

// Site isolation key extraction (scheme + "://" + eTLD+1) and address bar URL normalization.
class SiteKey {
	static final MULTI_SUFFIXES:Map<String, Bool> = [
		// UK
		"co.uk" => true,
		"org.uk" => true,
		"ac.uk" => true,
		"gov.uk" => true,
		"me.uk" => true,
		"net.uk" => true,
		"ltd.uk" => true,
		"plc.uk" => true,
		// Australia & New Zealand
		"com.au" => true,
		"net.au" => true,
		"org.au" => true,
		"edu.au" => true,
		"gov.au" => true,
		"asn.au" => true,
		"id.au" => true,
		"co.nz" => true,
		"net.nz" => true,
		"org.nz" => true,
		"govt.nz" => true,
		"ac.nz" => true,
		// Japan & Korea
		"co.jp" => true,
		"or.jp" => true,
		"ne.jp" => true,
		"ac.jp" => true,
		"go.jp" => true,
		"ed.jp" => true,
		"gr.jp" => true,
		"co.kr" => true,
		"or.kr" => true,
		"ne.kr" => true,
		"go.kr" => true,
		"ac.kr" => true,
		// China, Taiwan, Hong Kong, Singapore
		"com.cn" => true,
		"net.cn" => true,
		"org.cn" => true,
		"gov.cn" => true,
		"edu.cn" => true,
		"com.tw" => true,
		"org.tw" => true,
		"net.tw" => true,
		"edu.tw" => true,
		"gov.tw" => true,
		"com.hk" => true,
		"org.hk" => true,
		"net.hk" => true,
		"edu.hk" => true,
		"gov.hk" => true,
		"com.sg" => true,
		"org.sg" => true,
		"net.sg" => true,
		"edu.sg" => true,
		"gov.sg" => true,
		// India, South Africa, Middle East
		"co.in" => true,
		"net.in" => true,
		"org.in" => true,
		"gov.in" => true,
		"ac.in" => true,
		"co.za" => true,
		"org.za" => true,
		"net.za" => true,
		"gov.za" => true,
		"co.il" => true,
		"org.il" => true,
		"ac.il" => true,
		"gov.il" => true,
		// Americas
		"com.br" => true,
		"net.br" => true,
		"org.br" => true,
		"gov.br" => true,
		"edu.br" => true,
		"com.mx" => true,
		"org.mx" => true,
		"gob.mx" => true,
		"edu.mx" => true,
		"com.ar" => true,
		"org.ar" => true,
		"gob.ar" => true,
		"com.co" => true,
		"com.pe" => true,
		// Europe
		"com.tr" => true,
		"org.tr" => true,
		"gov.tr" => true,
		"com.ua" => true,
		"org.ua" => true,
		"net.ua" => true,
		"com.pl" => true,
		"net.pl" => true,
		"org.pl" => true,
		"com.es" => true,
		"nom.es" => true,
		"org.es" => true,
		"co.id" => true,
		"or.id" => true,
		"com.my" => true,
		"com.ph" => true,
		"com.vn" => true,
		"co.th" => true,
		// Common multi-tenant hosting suffixes
		"github.io" => true,
		"gitlab.io" => true,
		"pages.dev" => true,
		"vercel.app" => true,
		"netlify.app" => true,
		"herokuapp.com" => true,
		"appspot.com" => true,
		"cloudfront.net" => true,
		"web.app" => true,
		"firebaseapp.com" => true,
		"fly.dev" => true,
		"onrender.com" => true
	];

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
	public static function normalizeAddress(raw:String):String {
		if (raw == null) return "about:blank";
		var s = raw.trim();
		if (s == "") return "about:blank";
		var lower = s.toLowerCase();
		if (lower.startsWith("view-source:")) return "view-source:" + normalizeAddress(s.substr(12));
		if (lower == "about:blank" || lower.startsWith("about:")) return s;
		if (lower.startsWith("http://") || lower.startsWith("https://") || lower.startsWith("file://") || lower.startsWith("data:")) {
			return s;
		}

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
