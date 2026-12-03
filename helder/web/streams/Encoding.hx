package helder.web.streams;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.web.encoding.TextDecoder;
import helder.web.encoding.TextDecoder.TextDecoderOptions;

// WHATWG Encoding Standard §7.4: stateful streaming UTF-8 encoder for
// TextEncoderStream, preserving split surrogate pairs across chunk boundaries
// and replacing lone surrogates with U+FFFD.
class Utf8StreamEncoder {
	public final encoding:String = "utf-8";

	var pendingHigh:Int = -1;

	public function new() {}

	public function encode(chunk:String):Null<Bytes> {
		var n = chunk.length;
		if (n == 0) return null;

		var out = new BytesBuffer();
		var i = 0;

		if (pendingHigh >= 0) {
			var lead = pendingHigh;
			pendingHigh = -1;
			var c0 = StringTools.fastCodeAt(chunk, 0);
			if (c0 >= 0xDC00 && c0 <= 0xDFFF) {
				var cp = 0x10000 + ((lead - 0xD800) << 10) + (c0 - 0xDC00);
				out.addByte(0xF0 | (cp >> 18));
				out.addByte(0x80 | ((cp >> 12) & 0x3F));
				out.addByte(0x80 | ((cp >> 6) & 0x3F));
				out.addByte(0x80 | (cp & 0x3F));
				i = 1;
			} else {
				// Lone high surrogate from previous chunk -> U+FFFD
				out.addByte(0xEF);
				out.addByte(0xBF);
				out.addByte(0xBD);
			}
		}

		while (i < n) {
			var c = StringTools.fastCodeAt(chunk, i);
			if (c < 0x80) {
				out.addByte(c);
				i++;
			} else if (c < 0x800) {
				out.addByte(0xC0 | (c >> 6));
				out.addByte(0x80 | (c & 0x3F));
				i++;
			} else if (c >= 0xD800 && c <= 0xDBFF) {
				if (i + 1 < n) {
					var next = StringTools.fastCodeAt(chunk, i + 1);
					if (next >= 0xDC00 && next <= 0xDFFF) {
						var cp = 0x10000 + ((c - 0xD800) << 10) + (next - 0xDC00);
						out.addByte(0xF0 | (cp >> 18));
						out.addByte(0x80 | ((cp >> 12) & 0x3F));
						out.addByte(0x80 | ((cp >> 6) & 0x3F));
						out.addByte(0x80 | (cp & 0x3F));
						i += 2;
					} else {
						out.addByte(0xEF);
						out.addByte(0xBF);
						out.addByte(0xBD);
						i++;
					}
				} else {
					// Trailing high surrogate: hold until next chunk or flush()
					pendingHigh = c;
					i++;
				}
			} else if (c >= 0xDC00 && c <= 0xDFFF) {
				out.addByte(0xEF);
				out.addByte(0xBF);
				out.addByte(0xBD);
				i++;
			} else {
				out.addByte(0xE0 | (c >> 12));
				out.addByte(0x80 | ((c >> 6) & 0x3F));
				out.addByte(0x80 | (c & 0x3F));
				i++;
			}
		}

		return out.length > 0 ? out.getBytes() : null;
	}

	public function flush():Null<Bytes> {
		if (pendingHigh < 0) return null;
		pendingHigh = -1;
		var b = Bytes.alloc(3);
		b.set(0, 0xEF);
		b.set(1, 0xBF);
		b.set(2, 0xBD);
		return b;
	}
}

// WHATWG Encoding Standard §7.2: stateful streaming decoder wrapper over
// helder.web.encoding.TextDecoder for TextDecoderStream.
class TextStreamDecoder {
	public final encoding:String;
	public final fatal:Bool;
	public final ignoreBOM:Bool;

	final decoder:TextDecoder;

	public function new(label:String = "utf-8", ?options:TextDecoderOptions) {
		decoder = new TextDecoder(label, options);
		encoding = decoder.encoding;
		fatal = decoder.fatal;
		ignoreBOM = decoder.ignoreBOM;
	}

	public function decode(bytes:Null<Bytes>, offset:Int = 0, length:Int = 0):Null<String> {
		var s = decoder.decodeRange(bytes, offset, length, true);
		return s.length > 0 ? s : null;
	}

	public function flush():Null<String> {
		var s = decoder.decodeRange(null, 0, 0, false);
		return s.length > 0 ? s : null;
	}
}
