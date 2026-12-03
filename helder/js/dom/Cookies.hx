package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.Document;
import helder.js.Lib.*;
import helder.js.dom.Bind.*;

using StringTools;

private typedef Cookie = {name:String, value:String, domain:String, hostOnly:Bool, path:String, expires:Float, secure:Bool, sameSite:String, made:Float};

// document.cookie (HTML 3.1.3): a jar of each document's own (no
// network: none from a response, none shared), set and read as RFC 6265bis
// has a script do (a cookie string's name and value, its Expires, Max-Age,
// Domain, Path, Secure and SameSite; HttpOnly's never set from a script),
// read back as name=value pairs, the longest paths first, of the cookies
// that match the document's URL and have not expired.
class Cookies {
	static final jars = new haxe.ds.ObjectMap<Document, Array<Cookie>>();
	static var made = 0.0;

	public static function setup() {
		attr(proto("Document"), "cookie", t -> read(self(t, Document)), (t, v) -> write(self(t, Document), str(v)));
	}

	static function url(doc:Document):Url
		return Url.parse(doc.url) ?? Url.parse("about:blank");

	static function jar(doc:Document):Array<Cookie> {
		var j = jars.get(doc);
		if (j == null) jars.set(doc, j = []);
		return j;
	}

	static function read(doc:Document):String {
		var u = url(doc), host = (u.host ?? "").toLowerCase(), now = Date.now().getTime(), path = u.pathname();
		if (!path.startsWith("/")) path = "/";
		var list = jar(doc).filter(c -> c.expires > now && (c.hostOnly ? c.domain == host : domainMatch(host, c.domain)) && pathMatch(path, c.path)
			&& (!c.secure || u.scheme == "https"));
		haxe.ds.ArraySort.sort(list, (a, b) -> a.path.length != b.path.length ? b.path.length - a.path.length : a.made < b.made ? -1 : a.made > b.made ? 1 : 0);
		return [for (c in list) c.name == "" ? c.value : c.name + "=" + c.value].join("; ");
	}

	static function write(doc:Document, text:String) {
		if (hasControl(text)) return;
		var u = url(doc), host = (u.host ?? "").toLowerCase();
		var parts = text.split(";");
		var pair = parts.shift(), eq = pair.indexOf("=");
		var name = eq < 0 ? "" : trimWsp(pair.substr(0, eq));
		var value = eq < 0 ? trimWsp(pair) : trimWsp(pair.substr(eq + 1));
		if (name == "" && value == "") return;
		if (haxe.io.Bytes.ofString(name).length + haxe.io.Bytes.ofString(value).length > 4096) return;
		var expires = Math.POSITIVE_INFINITY, maxAge:Null<Float> = null, domain = "", path:Null<String> = null, secure = false, sameSite = "lax";
		for (a in parts) {
			var i = a.indexOf("="), key = trimWsp(i < 0 ? a : a.substr(0, i)).toLowerCase(), v = i < 0 ? "" : trimWsp(a.substr(i + 1));
			if (haxe.io.Bytes.ofString(v).length > 1024) continue;
			switch key {
				case "expires":
					var t = date(v);
					if (t != null) expires = t;
				case "max-age":
					if (~/^-?[0-9]+$/.match(v)) maxAge = Std.parseFloat(v);
				case "domain":
					if (v != "") {
						var d = (v.startsWith(".") ? v.substr(1) : v).toLowerCase();
						if (d != "") domain = d;
					}
				case "path":
					path = v.startsWith("/") ? v : null;
				case "secure":
					secure = true;
				case "httponly":
					// (a script's cookie is never HttpOnly: dropped, as a browser drops it)
					return;
				case "samesite":
					var lv = v.toLowerCase();
					if (lv == "none" || lv == "lax" || lv == "strict") sameSite = lv;
				case _:
			}
		}
		var now = Date.now().getTime();
		if (maxAge != null) expires = maxAge <= 0 ? Math.NEGATIVE_INFINITY : now + maxAge * 1000;
		if (sameSite == "none" && !secure) return;
		if (secure && u.scheme != "https") return;
		var hostOnly = domain == "";
		if (hostOnly) domain = host else if (!domainMatch(host, domain)) return;
		if (path == null) path = defaultPath(u);
		var lowerName = name.toLowerCase();
		if (lowerName.startsWith("__http-") || lowerName.startsWith("__host-http-")) return;
		if (lowerName.startsWith("__secure-") && !secure) return;
		if (lowerName.startsWith("__host-") && (!secure || !hostOnly || path != "/")) return;
		if (name == "") {
			var lowerVal = value.toLowerCase();
			if (lowerVal.startsWith("__secure-") || lowerVal.startsWith("__host-") || lowerVal.startsWith("__http-") || lowerVal.startsWith("__host-http-"))
				return;
		}
		var j = jar(doc), made = Cookies.made++;
		for (c in j.copy()) if (c.name == name && c.domain == domain && c.path == path) {
			made = c.made;
			j.remove(c);
		}
		if (expires <= now) return;
		j.push({name: name, value: value, domain: domain, hostOnly: hostOnly, path: path, expires: expires, secure: secure, sameSite: sameSite, made: made});
	}

	// RFC 6265bis: trim SP (0x20) and HTAB (0x09) only
	static function trimWsp(s:String):String {
		var start = 0, end = s.length;
		while (start < end) {
			var c = s.charCodeAt(start);
			if (c != 0x20 && c != 0x09) break;
			start++;
		}
		while (end > start) {
			var c = s.charCodeAt(end - 1);
			if (c != 0x20 && c != 0x09) break;
			end--;
		}
		return s.substring(start, end);
	}

	static function hasControl(s:String):Bool {
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			if (c < 0x20 && c != 0x09 || c == 0x7F) return true;
		}
		return false;
	}

	static function domainMatch(host:String, domain:String):Bool
		return host == domain || host.endsWith("." + domain) && !~/^[0-9.]+$/.match(host) && host.indexOf(":") < 0;

	static function pathMatch(path:String, cookie:String):Bool
		return path == cookie || path.startsWith(cookie) && (cookie.endsWith("/") || path.charAt(cookie.length) == "/");

	// (the URL's path up to its last /, or /)
	static function defaultPath(u:Url):String {
		var p = u.pathname();
		if (!p.startsWith("/")) return "/";
		var i = p.lastIndexOf("/");
		return i <= 0 ? "/" : p.substr(0, i);
	}

	// (a cookie date, RFC 6265's: its time, day of month, month and year tokens in any order; null when it is none)
	static function date(s:String):Null<Float> {
		var time:Null<Array<Int>> = null, day:Null<Int> = null, month:Null<Int> = null, year:Null<Int> = null;
		var months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
		for (token in ~/[\x09\x20-\x2F\x3B-\x40\x5B-\x60\x7B-\x7E]+/g.split(s)) {
			if (token == "") continue;
			var t = ~/^([0-9]{1,2}):([0-9]{1,2}):([0-9]{1,2})/;
			if (time == null && t.match(token)) {
				time = [Std.parseInt(t.matched(1)), Std.parseInt(t.matched(2)), Std.parseInt(t.matched(3))];
				continue;
			}
			if (day == null && ~/^[0-9]{1,2}([^0-9]|$)/.match(token)) {
				day = Std.parseInt(token);
				continue;
			}
			if (month == null && token.length >= 3 && months.indexOf(token.substr(0, 3).toLowerCase()) >= 0) {
				month = months.indexOf(token.substr(0, 3).toLowerCase());
				continue;
			}
			if (year == null && ~/^[0-9]{2,4}([^0-9]|$)/.match(token)) {
				year = Std.parseInt(token);
				if (year >= 70 && year <= 99) year += 1900 else if (year >= 0 && year <= 69) year += 2000;
				continue;
			}
		}
		if (time == null || day == null || month == null || year == null || day < 1 || day > 31 || year < 1601 || time[0] > 23 || time[1] > 59 || time[2] > 59)
			return null;
		var maxDay = switch month {
			case 3 | 5 | 8 | 10: 30;
			case 1: (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28;
			case _: 31;
		};
		if (day > maxDay) return null;
		return days(year, month + 1, day) * 86400000.0 + ((time[0] * 60 + time[1]) * 60 + time[2]) * 1000.0;
	}

	// (days since 1970-01-01 of a proleptic Gregorian date: Howard Hinnant's days_from_civil)
	static function days(y:Int, m:Int, d:Int):Float {
		if (m <= 2) y--;
		var era = Math.floor(y / 400), yoe = y - era * 400;
		var doy = Std.int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1;
		var doe = yoe * 365 + Std.int(yoe / 4) - Std.int(yoe / 100) + doy;
		return era * 146097.0 + doe - 719468;
	}
}
