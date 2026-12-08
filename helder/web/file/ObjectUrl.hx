package helder.web.file;

// W3C File API §7: in-memory Blob URL store (blob:<origin>/<uuid>).
@:typescript
class ObjectUrl {
	static final store = new Map<String, Blob>();
	static var seq:Int = 0;

	public static function create(blob:Blob, ?origin:String):String {
		var orig = origin != null && origin != "" ? origin : "null";
		var url = 'blob:$orig/${uuidV4()}';
		store.set(url, blob);
		return url;
	}

	public static function revoke(url:String):Void {
		if (url == null || url == "") return;
		store.remove(url);
	}

	public static function resolve(url:String):Null<Blob> {
		if (url == null || url == "") return null;
		return store.get(stripFragment(url));
	}

	// WHATWG Fetch §2.2: parse a single range header value (allowWhitespace = true).
	// Returns inclusive {start, end} byte offsets, or null if invalid/unsatisfiable.
	public static function parseSingleRange(headerValue:String, fullLength:Int):Null<ByteRange> {
		if (headerValue == null || !StringTools.startsWith(headerValue, "bytes")) return null;
		var len = headerValue.length;
		var pos = 5;
		while (pos < len && isHttpTabOrSpace(StringTools.fastCodeAt(headerValue, pos))) pos++;
		if (pos >= len || StringTools.fastCodeAt(headerValue, pos) != '='.code) return null;
		pos++;
		while (pos < len && isHttpTabOrSpace(StringTools.fastCodeAt(headerValue, pos))) pos++;
		var startBegin = pos;
		while (pos < len && isAsciiDigit(StringTools.fastCodeAt(headerValue, pos))) pos++;
		var startStr = headerValue.substr(startBegin, pos - startBegin);
		while (pos < len && isHttpTabOrSpace(StringTools.fastCodeAt(headerValue, pos))) pos++;
		if (pos >= len || StringTools.fastCodeAt(headerValue, pos) != '-'.code) return null;
		pos++;
		while (pos < len && isHttpTabOrSpace(StringTools.fastCodeAt(headerValue, pos))) pos++;
		var endBegin = pos;
		while (pos < len && isAsciiDigit(StringTools.fastCodeAt(headerValue, pos))) pos++;
		var endStr = headerValue.substr(endBegin, pos - endBegin);
		if (pos != len) return null;
		if (startStr.length == 0 && endStr.length == 0) return null;

		var fullF:Float = fullLength;
		if (startStr.length == 0) {
			var suffix = parseDigitsFloat(endStr);
			if (suffix <= 0 || fullLength <= 0) return null;
			var s = fullF > suffix ? Std.int(fullF - suffix) : 0;
			return {start: s, end: fullLength - 1};
		}
		var sF = parseDigitsFloat(startStr);
		if (sF >= fullF) return null;
		var s = Std.int(sF);
		if (endStr.length == 0) return {start: s, end: fullLength - 1};
		var eF = parseDigitsFloat(endStr);
		if (eF < sF) return null;
		var e = eF >= fullF ? fullLength - 1 : Std.int(eF);
		return {start: s, end: e};
	}

	static inline function isHttpTabOrSpace(c:Int):Bool
		return c == 0x09 || c == 0x20;

	static inline function isAsciiDigit(c:Int):Bool
		return c >= '0'.code && c <= '9'.code;

	static function parseDigitsFloat(s:String):Float {
		var n = 0.0;
		for (i in 0...s.length) n = n * 10.0 + (StringTools.fastCodeAt(s, i) - '0'.code);
		return n;
	}

	@:noCompletion public static function clear():Void
		store.clear();

	static function stripFragment(url:String):String {
		var hash = url.indexOf("#");
		return hash >= 0 ? url.substr(0, hash) : url;
	}

	static function uuidV4():String {
		seq++;
		var bytes = new Array<Int>();
		for (i in 0...16) {
			var r = Std.int(Math.random() * 256) ^ ((seq * 31 + i * 17) & 0xFF);
			bytes.push(r & 0xFF);
		}
		bytes[6] = (bytes[6] & 0x0F) | 0x40;
		bytes[8] = (bytes[8] & 0x3F) | 0x80;
		var hex = "0123456789abcdef";
		var buf = new StringBuf();
		for (i in 0...16) {
			if (i == 4 || i == 6 || i == 8 || i == 10) buf.addChar('-'.code);
			var b = bytes[i];
			buf.addChar(StringTools.fastCodeAt(hex, (b >> 4) & 0xF));
			buf.addChar(StringTools.fastCodeAt(hex, b & 0xF));
		}
		return buf.toString();
	}
}

@:structInit class ByteRange {
	public var start:Int;
	public var end:Int;
}
