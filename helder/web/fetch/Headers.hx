package helder.web.fetch;

import helder.web.fetch.Abortable.FetchError;
import helder.web.file.MimeType;

// Guard on a Headers instance (WHATWG Fetch 2.2.1).
enum abstract HeadersGuard(String) to String {
	var None = "none";
	var Immutable = "immutable";
	var RequestGuard = "request";
	var RequestNoCorsGuard = "request-no-cors";
	var ResponseGuard = "response";
}

@:structInit
private class HeaderPair {
	public var lower:String;
	public var orig:String;
	public var value:String;
}

// The Fetch Standard's Headers interface (fetch.spec.whatwg.org, 5.1): a
// case-insensitive multimap of HTTP header names and values with validation,
// guards, comma-joining on get(), separate preservation of Set-Cookie values
// for getSetCookie(), and sorted-and-combined iteration.
@:typescript
class Headers {
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public var guard:HeadersGuard = None;

	var list:Array<HeaderPair> = [];

	public function new(?init:Array<Array<String>>) {
		if (init != null) {
			for (pair in init) {
				if (pair.length != 2) throw FetchError.typeError("Headers init pair must have 2 elements");
				append(pair[0], pair[1]);
			}
		}
	}

	public static function ofMap(map:Map<String, String>):Headers {
		var h = new Headers();
		for (k => v in map)
			h.append(k, v);
		return h;
	}

	@:noCompletion public static function fromPairs(pairs:Array<Array<String>>, guard:HeadersGuard = None):Headers {
		var h = new Headers();
		for (pair in pairs) {
			if (pair.length >= 2 && isValidName(pair[0])) {
				var v = normalizeOrNull(pair[1]);
				if (v != null) h.list.push({lower: asciiLower(pair[0]), orig: pair[0], value: v});
			}
		}
		h.guard = guard;
		return h;
	}

	public function append(name:String, value:String):Void {
		var n = validateName(name);
		var v = normalizeValue(value);
		if (!validateGuard(n, v, true)) return;
		list.push({lower: n, orig: name, value: v});
		if (guard == RequestNoCorsGuard) removePrivilegedNoCorsHeaders();
	}

	public function delete(name:String):Void {
		var n = validateName(name);
		if (guard == Immutable) throw FetchError.typeError("Headers are immutable");
		if (guard == RequestGuard && isForbiddenRequestHeader(n, "")) return;
		if (guard == RequestNoCorsGuard && !isNoCorsSafelistedName(n) && n != "range") return;
		if (guard == ResponseGuard && isForbiddenResponseHeader(n)) return;
		var i = 0;
		while (i < list.length) {
			if (list[i].lower == n) list.splice(i, 1) else i++;
		}
	}

	public function get(name:String):Null<String> {
		var n = validateName(name);
		var first:Null<String> = null;
		var buf:Null<StringBuf> = null;
		for (pair in list) {
			if (pair.lower != n) continue;
			if (first == null) {
				first = pair.value;
			} else {
				if (buf == null) {
					buf = new StringBuf();
					buf.add(first);
				}
				buf.add(", ");
				buf.add(pair.value);
			}
		}
		return buf != null ? buf.toString() : first;
	}

	public function getSetCookie():Array<String> {
		var out:Array<String> = [];
		for (pair in list)
			if (pair.lower == "set-cookie") out.push(pair.value);
		return out;
	}

	public function has(name:String):Bool {
		var n = validateName(name);
		for (pair in list)
			if (pair.lower == n) return true;
		return false;
	}

	public function set(name:String, value:String):Void {
		var n = validateName(name);
		var v = normalizeValue(value);
		if (!validateGuard(n, v, false)) return;
		var replaced = false;
		var i = 0;
		while (i < list.length) {
			if (list[i].lower == n) {
				if (!replaced) {
					list[i].value = v;
					replaced = true;
					i++;
				} else {
					list.splice(i, 1);
				}
			} else {
				i++;
			}
		}
		if (!replaced) list.push({lower: n, orig: name, value: v});
		if (guard == RequestNoCorsGuard) removePrivilegedNoCorsHeaders();
	}

	@:noCompletion public function appendUnchecked(name:String, value:String):Void {
		var n = validateName(name);
		var v = normalizeValue(value);
		list.push({lower: n, orig: name, value: v});
	}

	@:noCompletion public function setUnchecked(name:String, value:String):Void {
		var n = validateName(name);
		var v = normalizeValue(value);
		var replaced = false;
		var i = 0;
		while (i < list.length) {
			if (list[i].lower == n) {
				if (!replaced) {
					list[i].value = v;
					replaced = true;
					i++;
				} else {
					list.splice(i, 1);
				}
			} else {
				i++;
			}
		}
		if (!replaced) list.push({lower: n, orig: name, value: v});
	}

	@:noCompletion public function deleteUnchecked(name:String):Void {
		var n = asciiLower(name);
		var i = 0;
		while (i < list.length) {
			if (list[i].lower == n) list.splice(i, 1) else i++;
		}
	}

	@:noCompletion public function fill(pairs:Array<Array<String>>):Void {
		for (pair in pairs) {
			if (pair.length != 2) throw FetchError.typeError("Headers init pair must have 2 elements");
			append(pair[0], pair[1]);
		}
	}

	// WHATWG Fetch "sort and combine": sorted ascending by byte-lowercased name;
	// non-set-cookie names combined with ", "; set-cookie entries kept separate.
	public function entries():Array<Array<String>>
		return sortedEntries();

	public function keys():Array<String>
		return [for (e in sortedEntries()) e[0]];

	public function values():Array<String>
		return [for (e in sortedEntries()) e[1]];

	public function forEach(callback:(value:String, key:String, headers:Headers) -> Void):Void {
		for (e in sortedEntries())
			callback(e[1], e[0], this);
	}

	@:noCompletion public function sortedEntries():Array<Array<String>> {
		var combined = new Map<String, String>();
		var cookies:Array<String> = [];
		for (pair in list) {
			var k = pair.lower, v = pair.value;
			if (k == "set-cookie") {
				cookies.push(v);
			} else {
				var cur = combined.get(k);
				combined.set(k, cur == null ? v : cur + ", " + v);
			}
		}
		var names = [for (k in combined.keys()) k];
		if (cookies.length > 0) names.push("set-cookie");
		names.sort(Reflect.compare);
		var out:Array<Array<String>> = [];
		for (name in names) {
			if (name == "set-cookie") {
				for (c in cookies)
					out.push(["set-cookie", c]);
			} else {
				var val = combined.get(name);
				out.push([name, val ?? ""]);
			}
		}
		return out;
	}

	// Preserves original header-name casing and order (used for copying Headers).
	@:noCompletion public function rawPairs():Array<Array<String>>
		return [for (pair in list) [pair.orig, pair.value]];

	// Combined pairs preserving first-seen original casing for HTTP wire transmission.
	@:noCompletion public function wirePairs():Array<Array<String>> {
		var order:Array<String> = [];
		var origName = new Map<String, String>();
		var combined = new Map<String, String>();
		var cookies:Array<Array<String>> = [];
		for (pair in list) {
			var k = pair.lower;
			if (k == "set-cookie") {
				cookies.push([pair.orig, pair.value]);
			} else {
				var cur = combined.get(k);
				if (cur == null) {
					order.push(k);
					origName.set(k, pair.orig);
					combined.set(k, pair.value);
				} else {
					combined.set(k, cur + ", " + pair.value);
				}
			}
		}
		var out:Array<Array<String>> = [];
		for (k in order) {
			var orig = origName.get(k) ?? k;
			var val = combined.get(k) ?? "";
			out.push([orig, val]);
		}
		for (c in cookies)
			out.push(c);
		return out;
	}

	@:noCompletion public function clone(newGuard:HeadersGuard = None):Headers {
		var h = new Headers();
		for (pair in list)
			h.list.push({lower: pair.lower, orig: pair.orig, value: pair.value});
		h.guard = newGuard;
		return h;
	}

	function validateGuard(lowerName:String, value:String, isAppend:Bool):Bool {
		return switch guard {
			case None:
				true;
			case Immutable:
				throw FetchError.typeError("Headers are immutable");
			case RequestGuard:
				!isForbiddenRequestHeader(lowerName, value);
			case RequestNoCorsGuard:
				var tempVal = value;
				if (isAppend) {
					var existing = getLower(lowerName);
					if (existing != null) tempVal = existing + ", " + value;
				}
				isNoCorsSafelistedRequestHeader(lowerName, tempVal);
			case ResponseGuard:
				!isForbiddenResponseHeader(lowerName);
		}
	}

	function getLower(lowerName:String):Null<String> {
		var first:Null<String> = null;
		var buf:Null<StringBuf> = null;
		for (pair in list) {
			if (pair.lower != lowerName) continue;
			if (first == null) {
				first = pair.value;
			} else {
				if (buf == null) {
					buf = new StringBuf();
					buf.add(first);
				}
				buf.add(", ");
				buf.add(pair.value);
			}
		}
		return buf != null ? buf.toString() : first;
	}

	function removePrivilegedNoCorsHeaders():Void {
		var i = 0;
		while (i < list.length) {
			if (list[i].lower == "range") list.splice(i, 1) else i++;
		}
	}

	// WHATWG Fetch §2.2.4: forbidden request-header.
	@:noCompletion public static function isForbiddenRequestHeader(lowerName:String, value:String):Bool {
		if (StringTools.startsWith(lowerName, "proxy-") || StringTools.startsWith(lowerName, "sec-")) return true;
		switch lowerName {
			case "accept-charset" | "accept-encoding" | "access-control-request-headers" | "access-control-request-method" | "available-dictionary" |
				"connection" | "content-length" | "cookie" | "cookie2" | "date" | "dictionary-id" | "dnt" | "expect" | "host" | "keep-alive" | "origin" |
				"referer" | "set-cookie" | "te" | "trailer" | "transfer-encoding" | "upgrade" | "via":
				return true;
			case "x-http-method" | "x-http-method-override" | "x-method-override":
				if (value.length > 0) {
					for (part in BodyCodec.splitHeaderValue(value)) {
						var upper = asciiUpper(part);
						if (upper == "CONNECT" || upper == "TRACE" || upper == "TRACK") return true;
					}
				}
				return false;
			case _:
				return false;
		}
	}

	// WHATWG Fetch §2.2.4: forbidden response-header name.
	@:noCompletion public static inline function isForbiddenResponseHeader(lowerName:String):Bool
		return lowerName == "set-cookie" || lowerName == "set-cookie2";

	// WHATWG Fetch §2.2.4: no-CORS-safelisted request-header name.
	@:noCompletion public static inline function isNoCorsSafelistedName(lowerName:String):Bool
		return lowerName == "accept" || lowerName == "accept-language" || lowerName == "content-language" || lowerName == "content-type";

	// WHATWG Fetch §2.2.4: CORS-safelisted request-header (including simple Range).
	@:noCompletion public static function isCorsSafelistedRequestHeader(lowerName:String, value:String):Bool {
		if (lowerName == "range") return isSimpleRangeHeaderValue(value);
		return isNoCorsSafelistedRequestHeader(lowerName, value);
	}

	// WHATWG Fetch §2.2.4: simple range header value ("bytes=<digits>-<digits>" with start <= end, or "bytes=<digits>-").
	@:noCompletion public static function isSimpleRangeHeaderValue(value:String):Bool {
		if (value == null || value.length > 128 || !StringTools.startsWith(value, "bytes=")) return false;
		var i = 6;
		var len = value.length;
		var startDigits = i;
		while (i < len) {
			var c = StringTools.fastCodeAt(value, i);
			if (c >= '0'.code && c <= '9'.code) i++ else break;
		}
		if (i == startDigits || i >= len || StringTools.fastCodeAt(value, i) != '-'.code) return false;
		var startStr = value.substr(startDigits, i - startDigits);
		i++; // skip '-'
		if (i == len) return true;
		var endDigits = i;
		while (i < len) {
			var c = StringTools.fastCodeAt(value, i);
			if (c >= '0'.code && c <= '9'.code) i++ else return false;
		}
		if (i == endDigits) return false;
		var endStr = value.substr(endDigits, i - endDigits);
		var startNum = Std.parseFloat(startStr);
		var endNum = Std.parseFloat(endStr);
		return !Math.isNaN(startNum) && !Math.isNaN(endNum) && startNum <= endNum;
	}

	// WHATWG Fetch §2.2.4: CORS-safelisted request-header (subset used by no-CORS).
	@:noCompletion public static function isNoCorsSafelistedRequestHeader(lowerName:String, value:String):Bool {
		if (!isNoCorsSafelistedName(lowerName)) return false;
		if (value.length > 128) return false;
		return switch lowerName {
			case "accept":
				!hasCorsUnsafeRequestByte(value);
			case "accept-language" | "content-language":
				isValidLanguageHeaderValue(value);
			case "content-type":
				if (hasCorsUnsafeRequestByte(value)) return false;
				var mime = MimeType.parse(value);
				if (mime == null) return false;
				var ess = mime.essence;
				ess == "application/x-www-form-urlencoded" || ess == "multipart/form-data" || ess == "text/plain";
			case _:
				false;
		}
	}

	static function hasCorsUnsafeRequestByte(s:String):Bool {
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c < 0x20 && c != 0x09) return true;
			if (c == 0x22 || c == 0x28 || c == 0x29 || c == 0x3A || c == 0x3C || c == 0x3E || c == 0x3F || c == 0x40 || c == 0x5B || c == 0x5C
				|| c == 0x5D || c == 0x7B || c == 0x7D || c == 0x7F)
				return true;
		}
		return false;
	}

	static function isValidLanguageHeaderValue(s:String):Bool {
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			var ok = (c >= 0x30 && c <= 0x39)
				|| (c >= 0x41 && c <= 0x5A)
				|| (c >= 0x61 && c <= 0x7A)
				|| c == 0x20
				|| c == 0x2A
				|| c == 0x2C
				|| c == 0x2D
				|| c == 0x2E
				|| c == 0x3B
				|| c == 0x3D;
			if (!ok) return false;
		}
		return true;
	}

	// WHATWG Fetch §2.2.4: CORS-safelisted response-header name.
	@:noCompletion public static function isCorsSafelistedResponseHeader(lowerName:String):Bool {
		return switch lowerName {
			case "cache-control" | "content-language" | "content-length" | "content-type" | "expires" | "last-modified" | "pragma":
				true;
			case _:
				false;
		}
	}

	// HTTP token characters (RFC 9110 section 5.6.2)
	@:noCompletion public static function isValidName(name:String):Bool {
		if (name == null || name.length == 0) return false;
		for (i in 0...name.length) {
			var c = StringTools.fastCodeAt(name, i);
			if (!isTokenChar(c)) return false;
		}
		return true;
	}

	static inline function isTokenChar(c:Int):Bool {
		if (c >= 'a'.code && c <= 'z'.code) return true;
		if (c >= 'A'.code && c <= 'Z'.code) return true;
		if (c >= '0'.code && c <= '9'.code) return true;
		return switch c {
			case '!'.code | '#'.code | '$'.code | '%'.code | '&'.code | '\''.code | '*'.code | '+'.code | '-'.code | '.'.code | '^'.code | '_'.code |
				'`'.code | '|'.code | '~'.code:
				true;
			case _:
				false;
		}
	}

	@:noCompletion public static function validateName(name:String):String {
		if (!isValidName(name)) throw FetchError.typeError('Invalid header name: "$name"');
		return asciiLower(name);
	}

	// WHATWG Fetch "normalize" + ByteString validation:
	// Reject non-ByteString (> 0xFF) anywhere; trim leading/trailing HTTP whitespace
	// (0x09, 0x0A, 0x0D, 0x20); reject NUL, CR, LF inside trimmed value.
	@:noCompletion public static function normalizeValue(value:String):String {
		var v = normalizeOrNull(value);
		if (v == null) throw FetchError.typeError("Invalid header value");
		return v;
	}

	static function normalizeOrNull(value:String):Null<String> {
		if (value == null) return "";
		var len = value.length;
		for (i in 0...len) {
			if (StringTools.fastCodeAt(value, i) > 0xFF) return null;
		}
		var start = 0;
		var end = len;
		while (start < end && isHttpWhitespace(StringTools.fastCodeAt(value, start)))
			start++;
		while (end > start && isHttpWhitespace(StringTools.fastCodeAt(value, end - 1)))
			end--;
		for (i in start...end) {
			var c = StringTools.fastCodeAt(value, i);
			if (c == 0 || c == 0x0A || c == 0x0D) return null;
		}
		return value.substr(start, end - start);
	}

	static inline function isHttpWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x20 || c == 0x0A || c == 0x0D;

	static function asciiLower(s:String):String
		return MimeType.asciiLower(s);

	static function asciiUpper(s:String):String {
		var buf = new StringBuf();
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			buf.addChar(c >= 0x61 && c <= 0x7A ? c - 32 : c);
		}
		return buf.toString();
	}
}
