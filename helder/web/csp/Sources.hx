package helder.web.csp;

import haxe.io.Bytes;
import helder.core.url.Url;
import helder.web.fetch.Integrity;

// An origin as CSP compares it: a tuple, or null where it is opaque.
typedef Origin = Null<{scheme:String, host:String, port:Null<Int>}>;

typedef HostSource = {scheme:Null<String>, host:String, port:Null<String>, path:String};

// What an inline element offers a source list (§6.7.3): its nonce, whether
// it can carry one at all and whether the parser inserted it.
typedef Inline = {nonce:String, nonceable:Bool, parserInserted:Bool};

// Source lists (CSP 3 §2.3.1) and their matching (§6.7.2, §6.7.3): the
// grammar of each kind of source expression and how one matches a URL, a
// nonce, a hash or integrity metadata.
class Sources {
	public static inline function space(c:Int):Bool
		return c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0x20;

	public static function trim(s:String):String {
		var a = 0, b = s.length;
		while (a < b && space(StringTools.fastCodeAt(s, a))) a++;
		while (b > a && space(StringTools.fastCodeAt(s, b - 1))) b--;
		return s.substring(a, b);
	}

	// (splitting on ASCII whitespace)
	public static function split(s:String):Array<String> {
		var out = [], i = 0;
		while (i < s.length) {
			while (i < s.length && space(StringTools.fastCodeAt(s, i))) i++;
			var start = i;
			while (i < s.length && !space(StringTools.fastCodeAt(s, i))) i++;
			if (i > start) out.push(s.substring(start, i));
		}
		return out;
	}

	public static function contains(list:Array<String>, keyword:String):Bool {
		for (e in list) if (e.toLowerCase() == keyword) return true;
		return false;
	}

	// (a URL's origin, per the URL Standard)
	public static function origin(url:Url):Origin {
		return switch url.scheme {
			case "blob":
				var inner = Url.parse(url.pathname());
				inner != null && (inner.scheme == "http" || inner.scheme == "https") ? origin(inner) : null;
			case "ftp" | "http" | "https" | "ws" | "wss": {scheme: url.scheme, host: url.host ?? "", port: url.port};
			case _: null;
		}
	}

	public static function defaultPort(scheme:String):Null<Int>
		return switch scheme {
			case "http" | "ws": 80;
			case "https" | "wss": 443;
			case "ftp": 21;
			case _: null;
		}

	// ---- the grammar

	static inline function alpha(c:Int):Bool
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code);

	static inline function digit(c:Int):Bool
		return c >= "0".code && c <= "9".code;

	static inline function hex(c:Int):Bool
		return digit(c) || (c >= "a".code && c <= "f".code) || (c >= "A".code && c <= "F".code);

	static function scheme(s:String):Bool {
		if (s == "" || !alpha(StringTools.fastCodeAt(s, 0))) return false;
		for (i in 1...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (!alpha(c) && !digit(c) && c != "+".code && c != "-".code && c != ".".code) return false;
		}
		return true;
	}

	// (scheme-source: its scheme-part, else null)
	public static function schemeSource(e:String):Null<String> {
		if (!StringTools.endsWith(e, ":")) return null;
		var s = e.substr(0, e.length - 1);
		return scheme(s) ? s : null;
	}

	public static function hostSource(e:String):Null<HostSource> {
		var rest = e, schemePart:Null<String> = null;
		var sep = rest.indexOf("://");
		if (sep >= 0) {
			schemePart = rest.substr(0, sep);
			if (!scheme(schemePart)) return null;
			rest = rest.substr(sep + 3);
		}
		var i = 0;
		if (StringTools.startsWith(rest, "*") && (rest.length == 1 || !StringTools.startsWith(rest, "*."))) i = 1;
		else {
			if (StringTools.startsWith(rest, "*.")) i = 2;
			var labels = 0;
			while (true) {
				var start = i;
				while (i < rest.length && hostChar(StringTools.fastCodeAt(rest, i))) i++;
				if (i == start) {
					// (a trailing dot: [ "." ])
					if (labels > 0 && StringTools.fastCodeAt(rest, i - 1) == ".".code) break;
					return null;
				}
				labels++;
				if (i < rest.length && StringTools.fastCodeAt(rest, i) == ".".code) i++;
				else break;
			}
		}
		var host = rest.substr(0, i);
		var port:Null<String> = null;
		if (i < rest.length && StringTools.fastCodeAt(rest, i) == ":".code) {
			var start = ++i;
			if (i < rest.length && StringTools.fastCodeAt(rest, i) == "*".code) i++;
			else while (i < rest.length && digit(StringTools.fastCodeAt(rest, i))) i++;
			if (i == start) return null;
			port = rest.substring(start, i);
		}
		var path = rest.substr(i);
		if (path != "" && !pathAbsolute(path)) return null;
		return {scheme: schemePart, host: host, port: port, path: path};
	}

	static inline function hostChar(c:Int):Bool
		return alpha(c) || digit(c) || c == "-".code;

	// (RFC 3986's path-absolute, without ";" or ",")
	static function pathAbsolute(p:String):Bool {
		if (StringTools.fastCodeAt(p, 0) != "/".code) return false;
		if (p.length > 1 && StringTools.fastCodeAt(p, 1) == "/".code) return false;
		var i = 1;
		while (i < p.length) {
			var c = StringTools.fastCodeAt(p, i);
			if (c == "%".code) {
				if (i + 2 >= p.length || !hex(StringTools.fastCodeAt(p, i + 1)) || !hex(StringTools.fastCodeAt(p, i + 2))) return false;
				i += 3;
				continue;
			}
			if (!(alpha(c) || digit(c) || "-._~!$&'()*+=:@/".indexOf(String.fromCharCode(c)) >= 0)) return false;
			i++;
		}
		return true;
	}

	static function base64(s:String):Bool {
		var i = 0;
		while (i < s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (!(alpha(c) || digit(c) || c == "+".code || c == "/".code || c == "-".code || c == "_".code)) break;
			i++;
		}
		if (i == 0) return false;
		var pad = s.length - i;
		if (pad > 2) return false;
		for (j in i...s.length) if (StringTools.fastCodeAt(s, j) != "=".code) return false;
		return true;
	}

	// (nonce-source: its base64-value, else null)
	public static function nonce(e:String):Null<String> {
		if (e.length < 9 || e.substr(0, 7).toLowerCase() != "'nonce-" || !StringTools.endsWith(e, "'")) return null;
		var v = e.substring(7, e.length - 1);
		return base64(v) ? v : null;
	}

	// (hash-source: its algorithm, lowercased, and base64-value, else null)
	public static function hash(e:String):Null<{algorithm:String, value:String}> {
		if (e.length < 3 || StringTools.fastCodeAt(e, 0) != "'".code || !StringTools.endsWith(e, "'")) return null;
		var dash = e.indexOf("-");
		if (dash < 0) return null;
		var algorithm = e.substring(1, dash).toLowerCase();
		if (algorithm != "sha256" && algorithm != "sha384" && algorithm != "sha512") return null;
		var v = e.substring(dash + 1, e.length - 1);
		return base64(v) ? {algorithm: algorithm, value: v} : null;
	}

	// ---- URL matching

	// (§6.7.2.7 does url match source list in origin with redirect count?)
	public static function matches(url:Url, list:Array<String>, self:Origin, redirects:Int):Bool {
		if (list.length == 0) return false;
		if (list.length == 1 && list[0].toLowerCase() == "'none'") return false;
		for (e in list) if (expression(url, e, self, redirects)) return true;
		return false;
	}

	// (§6.7.2.8 does url match expression in origin with redirect count?)
	public static function expression(url:Url, e:String, self:Origin, redirects:Int):Bool {
		if (e == "*" && (http(url.scheme) || self != null && url.scheme == self.scheme)) return true;
		var schemeOnly = schemeSource(e);
		if (schemeOnly != null) return schemePart(schemeOnly, url.scheme);
		var source = hostSource(e);
		if (source != null) {
			if (source.scheme != null && !schemePart(source.scheme, url.scheme)) return false;
			if (url.host == null) return false;
			if (source.scheme == null && (self == null || !schemePart(self.scheme, url.scheme))) return false;
			if (!hostPart(source.host, url)) return false;
			if (!portPart(source.port, url)) return false;
			if (source.path != "" && redirects == 0 && !pathPart(source.path, url.pathname())) return false;
			return true;
		}
		if (e.toLowerCase() == "'self'") {
			if (url.scheme == "blob" || self == null) return false;
			var other = origin(url);
			if (other != null && other.scheme == self.scheme && other.host == self.host && other.port == self.port) return true;
			// (the URL parser leaves a scheme's default port null: equal ports, or both their scheme's default)
			return self.host == url.host && self.port == url.port
				&& (url.scheme == "https" || url.scheme == "wss" || self.scheme == "http" && (url.scheme == "http" || url.scheme == "ws"));
		}
		return false;
	}

	static inline function http(s:String):Bool
		return s == "http" || s == "https";

	// (§6.7.2.9)
	public static function schemePart(a:String, b:String):Bool {
		a = a.toLowerCase();
		b = b.toLowerCase();
		return a == b || a == "http" && b == "https" || a == "ws" && (b == "wss" || b == "http" || b == "https") || a == "wss" && b == "https";
	}

	// (§6.7.2.10)
	public static function hostPart(pattern:String, url:Url):Bool {
		if (!domain(url)) return false;
		var host = (url.host ?? "").toLowerCase();
		if (pattern == "*") return true;
		if (StringTools.startsWith(pattern, "*.")) return StringTools.endsWith(host, pattern.substr(1).toLowerCase());
		return pattern.toLowerCase() == host;
	}

	// (a host that is a domain: not an IP address, an opaque host or empty)
	static function domain(url:Url):Bool {
		var host = url.host;
		if (host == null || host == "" || !url.special() || StringTools.startsWith(host, "[")) return false;
		var labels = host.split(".");
		if (labels.length == 4) {
			var numeric = true;
			for (l in labels) if (l == "" || !Lambda.foreach([for (i in 0...l.length) StringTools.fastCodeAt(l, i)], digit)) numeric = false;
			if (numeric) return false;
		}
		return true;
	}

	// (§6.7.2.11)
	public static function portPart(input:Null<String>, url:Url):Bool {
		if (input == "*") return true;
		var normalized = input == null ? null : Std.parseInt(input);
		if (normalized == url.port) return true;
		if (url.port == null && normalized == defaultPort(url.scheme)) return true;
		return false;
	}

	// (§6.7.2.12)
	public static function pathPart(a:String, b:String):Bool {
		if (a == "") return true;
		if (a == "/" && b == "") return true;
		var exact = !StringTools.endsWith(a, "/");
		var listA = a.split("/"), listB = b.split("/");
		if (listA.length > listB.length) return false;
		if (exact && listA.length != listB.length) return false;
		if (!exact) listA.pop();
		for (i in 0...listA.length) if (percentDecode(listA[i]).compare(percentDecode(listB[i])) != 0) return false;
		return true;
	}

	static function percentDecode(s:String):Bytes {
		var input = Bytes.ofString(s), out = new haxe.io.BytesBuffer(), i = 0;
		while (i < input.length) {
			var c = input.get(i);
			if (c == "%".code && i + 2 < input.length && hex(input.get(i + 1)) && hex(input.get(i + 2))) {
				out.addByte(Std.parseInt("0x" + input.getString(i + 1, 2)));
				i += 3;
			} else {
				out.addByte(c);
				i++;
			}
		}
		return out.getBytes();
	}

	// ---- nonces, hashes and integrity

	// (§6.7.2.3)
	public static function nonceMatches(nonce:String, list:Array<String>):Bool {
		if (nonce == "") return false;
		for (e in list) if (Sources.nonce(e) == nonce) return true;
		return false;
	}

	// (§6.7.2.4 does integrity metadata match source list?)
	public static function integrityMatches(metadata:String, list:Array<String>):Bool {
		var expressions = [for (e in list) if (hash(e) != null) hash(e)];
		if (expressions.length == 0) return false;
		var sources = Integrity.parse(metadata);
		if (sources.length == 0) return false;
		for (s in sources)
			if (!Lambda.exists(expressions, e -> e.algorithm == s.alg.toLowerCase() && e.value == s.val)) return false;
		return true;
	}

	// (§6.7.3.2 does a source list allow all inline behavior for type?)
	public static function allowsAllInline(list:Array<String>, type:String):Bool {
		var all = false;
		for (e in list) {
			if (nonce(e) != null || hash(e) != null) return false;
			var k = e.toLowerCase();
			if ((type == "script" || type == "script attribute" || type == "navigation") && k == "'strict-dynamic'") return false;
			if (k == "'unsafe-inline'") all = true;
		}
		return all;
	}

	// (§6.7.3.3 does element match source list for type and source?; el null for a javascript: navigation)
	public static function inlineMatches(el:Null<Inline>, list:Array<String>, type:String, source:String):Bool {
		if (allowsAllInline(list, type)) return true;
		if ((type == "script" || type == "style") && el != null && el.nonceable)
			for (e in list) {
				var n = nonce(e);
				if (n != null && el.nonce == n) return true;
			}
		var unsafeHashes = contains(list, "'unsafe-hashes'");
		if (type == "script" || type == "style" || unsafeHashes) {
			var bytes = Bytes.ofString(source);
			for (e in list) {
				if (e.toLowerCase() == "'strict-dynamic'") {
					if (type == "script" && el != null && !el.parserInserted) return true;
					continue;
				}
				var h = hash(e);
				if (h == null) continue;
				var actual = Integrity.digest(h.algorithm, bytes);
				if (actual == null) continue;
				var expected = StringTools.replace(StringTools.replace(h.value, "-", "+"), "_", "/");
				if (haxe.crypto.Base64.encode(actual) == expected) return true;
			}
		}
		return false;
	}
}
