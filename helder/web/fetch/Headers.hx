package helder.web.fetch;

import helder.web.fetch.Abortable.FetchError;

// Guard on a Headers instance (WHATWG Fetch 2.2.1).
enum abstract HeadersGuard(String) to String {
	var None = "none";
	var Immutable = "immutable";
}

// The Fetch Standard's Headers interface (fetch.spec.whatwg.org, 5.1): a
// case-insensitive multimap of HTTP header names and values with validation,
// comma-joining on get(), separate preservation of Set-Cookie values for
// getSetCookie(), and sorted-and-combined iteration.
@:typescript
class Headers {
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public var guard:HeadersGuard = None;

	var list:Array<Array<String>> = [];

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
				if (v != null) h.list.push([pair[0].toLowerCase(), v]);
			}
		}
		h.guard = guard;
		return h;
	}

	public function append(name:String, value:String):Void {
		var n = validateName(name);
		var v = normalizeValue(value);
		if (guard == Immutable) throw FetchError.typeError("Headers are immutable");
		list.push([n, v]);
	}

	public function delete(name:String):Void {
		var n = validateName(name);
		if (guard == Immutable) throw FetchError.typeError("Headers are immutable");
		var i = 0;
		while (i < list.length) {
			if (list[i][0] == n) list.splice(i, 1) else i++;
		}
	}

	public function get(name:String):Null<String> {
		var n = validateName(name);
		var first:Null<String> = null;
		var buf:Null<StringBuf> = null;
		for (pair in list) {
			if (pair[0] != n) continue;
			if (first == null) {
				first = pair[1];
			} else {
				if (buf == null) {
					buf = new StringBuf();
					buf.add(first);
				}
				buf.add(", ");
				buf.add(pair[1]);
			}
		}
		return buf != null ? buf.toString() : first;
	}

	public function getSetCookie():Array<String> {
		var out:Array<String> = [];
		for (pair in list)
			if (pair[0] == "set-cookie") out.push(pair[1]);
		return out;
	}

	public function has(name:String):Bool {
		var n = validateName(name);
		for (pair in list)
			if (pair[0] == n) return true;
		return false;
	}

	public function set(name:String, value:String):Void {
		var n = validateName(name);
		var v = normalizeValue(value);
		if (guard == Immutable) throw FetchError.typeError("Headers are immutable");
		var replaced = false;
		var i = 0;
		while (i < list.length) {
			if (list[i][0] == n) {
				if (!replaced) {
					list[i][1] = v;
					replaced = true;
					i++;
				} else {
					list.splice(i, 1);
				}
			} else {
				i++;
			}
		}
		if (!replaced) list.push([n, v]);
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
			var k = pair[0], v = pair[1];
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
				out.push([name, combined.get(name)]);
			}
		}
		return out;
	}

	@:noCompletion public function rawPairs():Array<Array<String>>
		return [for (pair in list) [pair[0], pair[1]]];

	@:noCompletion public function clone(newGuard:HeadersGuard = None):Headers {
		var h = new Headers();
		for (pair in list)
			h.list.push([pair[0], pair[1]]);
		h.guard = newGuard;
		return h;
	}

	// HTTP token characters (RFC 9110 section 5.6.2)
	@:noCompletion public static function isValidName(name:String):Bool {
		if (name == null || name.length == 0) return false;
		for (i in 0...name.length) {
			var c = name.charCodeAt(i);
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
		return name.toLowerCase();
	}

	// WHATWG Fetch "normalize" + ByteString validation: trim leading/trailing
	// HTTP tab/space; reject NUL, CR, LF, and non-ByteString (> 0xFF) code units.
	@:noCompletion public static function normalizeValue(value:String):String {
		var v = normalizeOrNull(value);
		if (v == null) throw FetchError.typeError("Invalid header value");
		return v;
	}

	static function normalizeOrNull(value:String):Null<String> {
		if (value == null) return "";
		var start = 0;
		var end = value.length;
		while (start < end && isHttpWhitespace(value.charCodeAt(start)))
			start++;
		while (end > start && isHttpWhitespace(value.charCodeAt(end - 1)))
			end--;
		for (i in start...end) {
			var c = value.charCodeAt(i);
			if (c == 0 || c == 0x0A || c == 0x0D || c > 0xFF) return null;
		}
		// (also check trimmed edges for NUL/CR/LF/non-ByteString)
		for (i in 0...start) {
			var c = value.charCodeAt(i);
			if (c == 0 || c == 0x0A || c == 0x0D || c > 0xFF) return null;
		}
		for (i in end...value.length) {
			var c = value.charCodeAt(i);
			if (c == 0 || c == 0x0A || c == 0x0D || c > 0xFF) return null;
		}
		return value.substr(start, end - start);
	}

	static inline function isHttpWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x20 || c == 0x0A || c == 0x0D;
}
