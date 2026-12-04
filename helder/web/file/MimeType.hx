package helder.web.file;

import haxe.io.Bytes;

// WHATWG MIME Sniffing Standard §4: MIME type representation, parsing,
// serialization, and group predicates (mimesniff.spec.whatwg.org).
@:typescript
class MimeType {
	public final type:String;
	public final subtype:String;
	public var essence(get, never):String;

	@:noCompletion public final parameterNames:Array<String>;
	@:noCompletion public final parameters:Map<String, String>;

	public function new(type:String, subtype:String, ?parameterNames:Array<String>, ?parameters:Map<String, String>) {
		this.type = type;
		this.subtype = subtype;
		this.parameterNames = parameterNames ?? [];
		this.parameters = parameters ?? new Map<String, String>();
	}

	function get_essence():String
		return type + "/" + subtype;

	public function getParameter(name:String):Null<String>
		return parameters.get(asciiLower(name));

	public function hasParameter(name:String):Bool
		return parameters.exists(asciiLower(name));

	// WHATWG MIME Sniffing §4.4: parse a MIME type.
	// Returns null on failure.
	public static function parse(input:String):Null<MimeType> {
		if (input == null) return null;
		// 1. Remove any leading and trailing HTTP whitespace from input.
		var start = 0;
		var end = input.length;
		while (start < end && isHttpWhitespace(StringTools.fastCodeAt(input, start)))
			start++;
		while (end > start && isHttpWhitespace(StringTools.fastCodeAt(input, end - 1)))
			end--;

		var pos = start;

		// 3. Collect a sequence of code points that are not U+002F (/) from input.
		var typeStart = pos;
		while (pos < end && StringTools.fastCodeAt(input, pos) != '/'.code)
			pos++;
		var rawType = input.substr(typeStart, pos - typeStart);
		// 4. If type is empty or does not solely contain HTTP token code points, return failure.
		if (rawType.length == 0 || !isHttpToken(rawType)) return null;
		// 5. If position is past the end of input, return failure.
		if (pos >= end) return null;
		// 6. Advance position by 1 (skip '/').
		pos++;

		// 7. Collect a sequence of code points that are not U+003B (;) from input.
		var subStart = pos;
		while (pos < end && StringTools.fastCodeAt(input, pos) != ';'.code)
			pos++;
		// 8. Remove any trailing HTTP whitespace from subtype.
		var subEnd = pos;
		while (subEnd > subStart && isHttpWhitespace(StringTools.fastCodeAt(input, subEnd - 1)))
			subEnd--;
		var rawSubtype = input.substr(subStart, subEnd - subStart);
		// 9. If subtype is empty or does not solely contain HTTP token code points, return failure.
		if (rawSubtype.length == 0 || !isHttpToken(rawSubtype)) return null;

		var typeLower = asciiLower(rawType);
		var subtypeLower = asciiLower(rawSubtype);
		var paramNames:Array<String> = [];
		var params = new Map<String, String>();

		// 11. While position is not past the end of input:
		while (pos < end) {
			// 11.1 Advance position by 1 (skip ';').
			pos++;
			// 11.2 Collect HTTP whitespace.
			while (pos < end && isHttpWhitespace(StringTools.fastCodeAt(input, pos)))
				pos++;
			// 11.3 Collect parameterName up to ';' or '='.
			var nameStart = pos;
			while (pos < end) {
				var c = StringTools.fastCodeAt(input, pos);
				if (c == ';'.code || c == '='.code) break;
				pos++;
			}
			var paramName = asciiLower(input.substr(nameStart, pos - nameStart));
			// 11.5 If position is not past the end:
			if (pos < end) {
				if (StringTools.fastCodeAt(input, pos) == ';'.code) continue;
				pos++; // skip '='
			}
			// 11.6 If position is past the end, break.
			if (pos >= end) break;

			var paramValue:String;
			// 11.8 If code point at position is '"':
			if (StringTools.fastCodeAt(input, pos) == '"'.code) {
				var quoted = collectHttpQuotedString(input, pos, end);
				paramValue = quoted.value;
				pos = quoted.nextPos;
				// Collect up to ';' and ignore trailing characters.
				while (pos < end && StringTools.fastCodeAt(input, pos) != ';'.code)
					pos++;
			} else {
				var valStart = pos;
				while (pos < end && StringTools.fastCodeAt(input, pos) != ';'.code)
					pos++;
				var valEnd = pos;
				while (valEnd > valStart && isHttpWhitespace(StringTools.fastCodeAt(input, valEnd - 1)))
					valEnd--;
				paramValue = input.substr(valStart, valEnd - valStart);
				if (paramValue.length == 0) continue;
			}

			// 11.10 Validate and store first occurrence of parameterName.
			if (paramName.length > 0 && isHttpToken(paramName) && isHttpQuotedStringToken(paramValue) && !params.exists(paramName)) {
				paramNames.push(paramName);
				params.set(paramName, paramValue);
			}
		}

		return new MimeType(typeLower, subtypeLower, paramNames, params);
	}

	// WHATWG MIME Sniffing §4.4: parse a MIME type from bytes (isomorphic decode).
	public static function parseBytes(bytes:Bytes):Null<MimeType> {
		if (bytes == null) return null;
		var buf = new StringBuf();
		for (i in 0...bytes.length)
			buf.addChar(bytes.get(i));
		return parse(buf.toString());
	}

	// WHATWG MIME Sniffing §4.5: serialize a MIME type.
	public function serialize():String {
		var buf = new StringBuf();
		buf.add(type);
		buf.addChar('/'.code);
		buf.add(subtype);
		for (name in parameterNames) {
			var value = parameters.get(name);
			if (value == null) continue;
			buf.addChar(';'.code);
			buf.add(name);
			buf.addChar('='.code);
			if (value.length == 0 || !isHttpToken(value)) {
				buf.addChar('"'.code);
				for (i in 0...value.length) {
					var c = StringTools.fastCodeAt(value, i);
					if (c == '"'.code || c == '\\'.code) buf.addChar('\\'.code);
					buf.addChar(c);
				}
				buf.addChar('"'.code);
			} else {
				buf.add(value);
			}
		}
		return buf.toString();
	}

	// WHATWG MIME Sniffing §4.6: MIME type groups.
	public function isXml():Bool {
		if (StringTools.endsWith(subtype, "+xml")) return true;
		return (type == "text" || type == "application") && subtype == "xml";
	}

	public function isHtml():Bool
		return type == "text" && subtype == "html";

	public function isJson():Bool {
		if (StringTools.endsWith(subtype, "+json")) return true;
		return (type == "application" || type == "text") && subtype == "json";
	}

	public function isJavaScript():Bool {
		return switch essence {
			case "application/ecmascript" | "application/javascript" | "application/x-ecmascript" | "application/x-javascript" | "text/ecmascript" |
				"text/javascript" | "text/javascript1.0" | "text/javascript1.1" | "text/javascript1.2" | "text/javascript1.3" | "text/javascript1.4" |
				"text/javascript1.5" | "text/jscript" | "text/livescript" | "text/x-ecmascript" | "text/x-javascript":
				true;
			case _:
				false;
		}
	}

	// W3C File API §3.1: normalize Blob.slice contentType (ASCII printable lowercase).
	// If any code unit is < 0x20 or > 0x7E, returns ""; otherwise ASCII lowercase.
	public static function normalizeBlobType(raw:String):String {
		if (raw == null || raw.length == 0) return "";
		var buf = new StringBuf();
		for (i in 0...raw.length) {
			var c = StringTools.fastCodeAt(raw, i);
			if (c < 0x20 || c > 0x7E) return "";
			buf.addChar(c >= 0x41 && c <= 0x5A ? c + 32 : c);
		}
		return buf.toString();
	}

	// WHATWG MIME Sniffing §4.4/§4.5: parse and serialize a Blob/File MIME type string.
	public static function parseBlobType(raw:String):String {
		if (raw == null || raw.length == 0) return "";
		var parsed = parse(raw);
		return parsed != null ? parsed.serialize() : "";
	}

	// WHATWG Fetch §2.2 / RFC 9110: HTTP token code points.
	public static function isHttpToken(s:String):Bool {
		if (s == null || s.length == 0) return false;
		for (i in 0...s.length) {
			if (!isHttpTokenChar(StringTools.fastCodeAt(s, i))) return false;
		}
		return true;
	}

	// WHATWG MIME Sniffing §3: HTTP quoted-string token code points
	// (U+0009 TAB, U+0020..U+007E, U+0080..U+00FF).
	public static function isHttpQuotedStringToken(s:String):Bool {
		if (s == null) return false;
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (!(c == 0x09 || (c >= 0x20 && c <= 0x7E) || (c >= 0x80 && c <= 0xFF))) return false;
		}
		return true;
	}

	// WHATWG Fetch §2.2: HTTP whitespace (0x09, 0x0A, 0x0D, 0x20).
	@:noCompletion public static inline function isHttpWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x0A || c == 0x0D || c == 0x20;

	@:noCompletion public static inline function isHttpTokenChar(c:Int):Bool {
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

	@:noCompletion public static function asciiLower(s:String):String {
		var buf = new StringBuf();
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			buf.addChar(c >= 0x41 && c <= 0x5A ? c + 32 : c);
		}
		return buf.toString();
	}

	// WHATWG Fetch §2.2: collect an HTTP quoted string (extract-value = true).
	static function collectHttpQuotedString(input:String, pos:Int, end:Int):{value:String, nextPos:Int} {
		var out = new StringBuf();
		// Assert input[pos] == '"', advance past opening quote.
		pos++;
		while (pos < end) {
			var c = StringTools.fastCodeAt(input, pos);
			if (c == '"'.code) {
				pos++;
				break;
			}
			if (c == '\\'.code) {
				pos++;
				if (pos >= end) {
					out.addChar('\\'.code);
					break;
				}
				out.addChar(StringTools.fastCodeAt(input, pos));
				pos++;
			} else {
				out.addChar(c);
				pos++;
			}
		}
		return {value: out.toString(), nextPos: pos};
	}
}
