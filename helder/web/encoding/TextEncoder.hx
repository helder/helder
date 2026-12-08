package helder.web.encoding;

import haxe.io.Bytes;

typedef EncodeIntoResult = {
	var read:Int;
	var written:Int;
}

// WHATWG Encoding Standard §7.3: TextEncoder (UTF-8 only, USVString semantics:
// lone surrogates are replaced with U+FFFD).
class TextEncoder {
	public var encoding(default, never):String = "utf-8";

	public function new() {}

	// Encode a UTF-16 string to UTF-8 bytes, converting lone surrogates to U+FFFD.
	public function encode(input:String = ""):Bytes {
		var n = input.length;
		if (n == 0) return Bytes.alloc(0);
		// Pass 1: exact UTF-8 byte length (avoids reallocation and copying).
		var byteLen = 0;
		var i = 0;
		while (i < n) {
			var c = StringTools.fastCodeAt(input, i);
			if (c < 0x80) {
				byteLen += 1;
				i++;
			} else if (c < 0x800) {
				byteLen += 2;
				i++;
			} else if (c >= 0xd800 && c <= 0xdbff && i + 1 < n) {
				var next = StringTools.fastCodeAt(input, i + 1);
				if (next >= 0xdc00 && next <= 0xdfff) {
					byteLen += 4;
					i += 2;
				} else {
					byteLen += 3;
					i++;
				}
			} else {
				// BMP >= 0x800 or lone surrogate (encoded as U+FFFD, 3 bytes)
				byteLen += 3;
				i++;
			}
		}
		var out = Bytes.alloc(byteLen);
		writeUtf8(input, out, 0, byteLen);
		return out;
	}

	// Encode into an existing Bytes buffer slice [offset, offset + length) without
	// writing partial multi-byte sequences or splitting surrogate pairs.
	public function encodeInto(source:String, destination:Bytes, offset:Int = 0, ?length:Int):EncodeIntoResult {
		var cap = length != null ? length : (destination.length - offset);
		if (cap <= 0 || source.length == 0) return {read: 0, written: 0};
		return writeUtf8(source, destination, offset, cap);
	}

	static function writeUtf8(s:String, dest:Bytes, offset:Int, capacity:Int):EncodeIntoResult {
		var n = s.length;
		var read = 0;
		var written = 0;
		while (read < n && written < capacity) {
			var c = StringTools.fastCodeAt(s, read);
			if (c < 0x80) {
				dest.set(offset + written, c);
				written += 1;
				read += 1;
			} else if (c < 0x800) {
				if (written + 2 > capacity) break;
				dest.set(offset + written, 0xc0 | (c >> 6));
				dest.set(offset + written + 1, 0x80 | (c & 0x3f));
				written += 2;
				read += 1;
			} else if (c >= 0xd800 && c <= 0xdbff) {
				if (read + 1 < n) {
					var next = StringTools.fastCodeAt(s, read + 1);
					if (next >= 0xdc00 && next <= 0xdfff) {
						if (written + 4 > capacity) break;
						var cp = 0x10000 + ((c - 0xd800) << 10) + (next - 0xdc00);
						dest.set(offset + written, 0xf0 | (cp >> 18));
						dest.set(offset + written + 1, 0x80 | ((cp >> 12) & 0x3f));
						dest.set(offset + written + 2, 0x80 | ((cp >> 6) & 0x3f));
						dest.set(offset + written + 3, 0x80 | (cp & 0x3f));
						written += 4;
						read += 2;
						continue;
					}
				}
				// Lone high surrogate -> U+FFFD
				if (written + 3 > capacity) break;
				dest.set(offset + written, 0xef);
				dest.set(offset + written + 1, 0xbf);
				dest.set(offset + written + 2, 0xbd);
				written += 3;
				read += 1;
			} else if (c >= 0xdc00 && c <= 0xdfff) {
				// Lone low surrogate -> U+FFFD
				if (written + 3 > capacity) break;
				dest.set(offset + written, 0xef);
				dest.set(offset + written + 1, 0xbf);
				dest.set(offset + written + 2, 0xbd);
				written += 3;
				read += 1;
			} else {
				if (written + 3 > capacity) break;
				dest.set(offset + written, 0xe0 | (c >> 12));
				dest.set(offset + written + 1, 0x80 | ((c >> 6) & 0x3f));
				dest.set(offset + written + 2, 0x80 | (c & 0x3f));
				written += 3;
				read += 1;
			}
		}
		return {read: read, written: written};
	}
}
