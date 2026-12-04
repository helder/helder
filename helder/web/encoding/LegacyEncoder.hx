package helder.web.encoding;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.web.encoding.Encodings;

// WHATWG Encoding Standard §8–§15 legacy encoders + URL query & form
// percent-encoding in HTML error mode (https://encoding.spec.whatwg.org/).
// Lazily uses reverse code-point maps derived from Tables (tables.bin) with
// zero extra embedded binary data.
class LegacyEncoder {
	static inline var ISO_ASCII = 0;
	static inline var ISO_ROMAN = 1;
	static inline var ISO_JIS0208 = 2;

	static final HEX = "0123456789ABCDEF";

	// Encode `input` with the WHATWG output encoding for `encodingLabel`.
	// If `htmlErrorMode` is true, unencodable code points emit ASCII "&#<decimal>;".
	public static function encode(input:String, encodingLabel:String, htmlErrorMode:Bool = true):Bytes {
		var resolved = Encodings.fromLabel(encodingLabel);
		var enc = resolved != null ? Encodings.outputEncoding(resolved) : UTF_8;
		var out = new BytesBuffer();
		encodeForEncoding(input, enc, b -> out.addByte(b), cp -> {
			if (htmlErrorMode) {
				var s = "&#" + cp + ";";
				for (i in 0...s.length) out.addByte(StringTools.fastCodeAt(s, i));
			} else {
				throw EncodingError.typeError('Code point U+${StringTools.hex(cp, 4)} cannot be encoded in ${Encodings.name(enc)}.');
			}
		});
		return out.getBytes();
	}

	// WHATWG URL Standard §4.3 query state percent-encoding for non-UTF-8 document encodings.
	// Returns null if `encodingLabel` resolves to UTF-8 (or is unknown) so Url.hx uses its fast UTF-8 path.
	public static function encodeQuery(query:String, encodingLabel:String, isSpecial:Bool):Null<String> {
		var resolved = Encodings.fromLabel(encodingLabel);
		if (resolved == null) return null;
		var enc = Encodings.outputEncoding(resolved);
		if (enc == UTF_8) return null;

		var buf = new StringBuf();
		encodeForEncoding(query, enc, b -> {
			if (b < 0x20 || b > 0x7E || b == 0x20 || b == 0x22 || b == 0x23 || b == 0x3C || b == 0x3E || (isSpecial && b == 0x27)) {
				buf.addChar("%".code);
				buf.addChar(StringTools.fastCodeAt(HEX, (b >>> 4) & 0xF));
				buf.addChar(StringTools.fastCodeAt(HEX, b & 0xF));
			} else {
				buf.addChar(b);
			}
		}, cp -> {
			buf.add("%26%23");
			buf.add(cp);
			buf.add("%3B");
		});
		return buf.toString();
	}

	// WHATWG URL Standard §5.2 application/x-www-form-urlencoded serializer using `encodingLabel`.
	public static function encodeForm(input:String, encodingLabel:String):String {
		var resolved = Encodings.fromLabel(encodingLabel);
		var enc = resolved != null ? Encodings.outputEncoding(resolved) : UTF_8;
		var buf = new StringBuf();
		encodeForEncoding(input, enc, b -> {
			if (b == 0x20) {
				buf.addChar("+".code);
			} else if (b == 0x2A || b == 0x2D || b == 0x2E || b == 0x5F || (b >= 0x30 && b <= 0x39)
				|| (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)) {
				buf.addChar(b);
			} else {
				buf.addChar("%".code);
				buf.addChar(StringTools.fastCodeAt(HEX, (b >>> 4) & 0xF));
				buf.addChar(StringTools.fastCodeAt(HEX, b & 0xF));
			}
		}, cp -> {
			buf.add("%26%23");
			buf.add(cp);
			buf.add("%3B");
		});
		return buf.toString();
	}

	// Run the WHATWG encoder for `enc` across all Unicode scalar values of `input`
	// (lone surrogates replaced with U+FFFD per USVString conversion).
	public static function encodeForEncoding(input:String, enc:Encoding, emitByte:Int->Void, emitError:Int->Void):Void {
		enc = Encodings.outputEncoding(enc);
		var singleRev:Null<Map<Int, Int>> = Encodings.isSingleByte(enc) ? Tables.singleByteReverse(Encodings.singleByteTableIndex(enc)) : null;
		var gbRev:Null<Map<Int, Int>> = (enc == GBK || enc == GB18030) ? Tables.gb18030Reverse() : null;
		var big5Rev:Null<Map<Int, Int>> = enc == BIG5 ? Tables.big5Reverse() : null;
		var jisRev:Null<Map<Int, Int>> = (enc == EUC_JP || enc == ISO_2022_JP) ? Tables.jis0208Reverse() : null;
		var sjisRev:Null<Map<Int, Int>> = enc == SHIFT_JIS ? Tables.shiftJisReverse() : null;
		var krRev:Null<Map<Int, Int>> = enc == EUC_KR ? Tables.eucKrReverse() : null;

		var isoState = ISO_ASCII;
		var i = 0;
		var len = input.length;

		while (i < len) {
			var c = StringTools.fastCodeAt(input, i++);
			var cp:Int;
			if (c >= 0xD800 && c <= 0xDBFF) {
				if (i < len) {
					var lo = StringTools.fastCodeAt(input, i);
					if (lo >= 0xDC00 && lo <= 0xDFFF) {
						i++;
						cp = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
					} else {
						cp = 0xFFFD;
					}
				} else {
					cp = 0xFFFD;
				}
			} else if (c >= 0xDC00 && c <= 0xDFFF) {
				cp = 0xFFFD;
			} else {
				cp = c;
			}

			if (singleRev != null) {
				// §9.2 Single-byte encoder
				if (cp <= 0x7F) {
					emitByte(cp);
				} else {
					var b = singleRev.get(cp);
					if (b != null) emitByte(b) else emitError(cp);
				}
			} else {
				switch enc {
					case UTF_8:
						if (cp < 0x80) {
							emitByte(cp);
						} else if (cp < 0x800) {
							emitByte(0xC0 | (cp >>> 6));
							emitByte(0x80 | (cp & 0x3F));
						} else if (cp < 0x10000) {
							emitByte(0xE0 | (cp >>> 12));
							emitByte(0x80 | ((cp >>> 6) & 0x3F));
							emitByte(0x80 | (cp & 0x3F));
						} else {
							emitByte(0xF0 | (cp >>> 18));
							emitByte(0x80 | ((cp >>> 12) & 0x3F));
							emitByte(0x80 | ((cp >>> 6) & 0x3F));
							emitByte(0x80 | (cp & 0x3F));
						}

					case GBK | GB18030:
						// §10.2.2 GB18030 / GBK encoder
						var isGbk = enc == GBK;
						if (cp <= 0x7F) {
							emitByte(cp);
						} else if (cp == 0xE5E5) {
							emitError(cp);
						} else if (isGbk && cp == 0x20AC) {
							emitByte(0x80);
						} else {
							var ptr = gbRev.get(cp);
							if (ptr != null) {
								var lead = Std.int(ptr / 190) + 0x81;
								var trail = ptr % 190;
								var offset = trail < 0x3F ? 0x40 : 0x41;
								emitByte(lead);
								emitByte(trail + offset);
							} else if (isGbk) {
								emitError(cp);
							} else {
								var rptr = Tables.gb18030RangesPointer(cp);
								var b1 = Std.int(rptr / 12600);
								rptr = rptr % 12600;
								var b2 = Std.int(rptr / 1260);
								rptr = rptr % 1260;
								var b3 = Std.int(rptr / 10);
								var b4 = rptr % 10;
								emitByte(b1 + 0x81);
								emitByte(b2 + 0x30);
								emitByte(b3 + 0x81);
								emitByte(b4 + 0x30);
							}
						}

					case BIG5:
						// §11.1.2 Big5 encoder
						if (cp <= 0x7F) {
							emitByte(cp);
						} else {
							var ptr = big5Rev.get(cp);
							if (ptr == null) {
								emitError(cp);
							} else {
								var lead = Std.int(ptr / 157) + 0x81;
								var trail = ptr % 157;
								var offset = trail < 0x3F ? 0x40 : 0x62;
								emitByte(lead);
								emitByte(trail + offset);
							}
						}

					case EUC_JP:
						// §13.1.2 EUC-JP encoder
						if (cp <= 0x7F) {
							emitByte(cp);
						} else if (cp == 0x00A5) {
							emitByte(0x5C);
						} else if (cp == 0x203E) {
							emitByte(0x7E);
						} else if (cp >= 0xFF61 && cp <= 0xFF9F) {
							emitByte(0x8E);
							emitByte(cp - 0xFF61 + 0xA1);
						} else {
							var lookup = cp == 0x2212 ? 0xFF0D : cp;
							var ptr = jisRev.get(lookup);
							if (ptr == null) {
								emitError(cp);
							} else {
								emitByte(Std.int(ptr / 94) + 0xA1);
								emitByte((ptr % 94) + 0xA1);
							}
						}

					case ISO_2022_JP:
						// §13.2.2 ISO-2022-JP stateful encoder
						var done = false;
						while (!done) {
							if ((isoState == ISO_ASCII || isoState == ISO_ROMAN) && (cp == 0x000E || cp == 0x000F || cp == 0x001B)) {
								emitError(0xFFFD);
								done = true;
							} else if (isoState == ISO_ASCII && cp <= 0x7F) {
								emitByte(cp);
								done = true;
							} else if (isoState == ISO_ROMAN && cp <= 0x7F && cp != 0x5C && cp != 0x7E) {
								emitByte(cp);
								done = true;
							} else if (cp <= 0x7F) {
								isoState = ISO_ASCII;
								emitByte(0x1B);
								emitByte(0x28);
								emitByte(0x42);
								// reprocess cp in ASCII state
							} else if ((cp == 0x00A5 || cp == 0x203E) && isoState == ISO_ROMAN) {
								emitByte(cp == 0x00A5 ? 0x5C : 0x7E);
								done = true;
							} else if (cp == 0x00A5 || cp == 0x203E) {
								isoState = ISO_ROMAN;
								emitByte(0x1B);
								emitByte(0x28);
								emitByte(0x4A);
								// reprocess cp in Roman state
							} else {
								var mapped = cp;
								if (mapped == 0x2212) mapped = 0xFF0D;
								else if (mapped >= 0xFF61 && mapped <= 0xFF9F) mapped = Tables.ISO_2022_JP_KATAKANA[mapped - 0xFF61];
								var ptr = jisRev.get(mapped);
								if (ptr == null) {
									if (isoState == ISO_JIS0208) {
										isoState = ISO_ASCII;
										emitByte(0x1B);
										emitByte(0x28);
										emitByte(0x42);
									}
									emitError(cp);
									done = true;
								} else if (isoState != ISO_JIS0208) {
									isoState = ISO_JIS0208;
									emitByte(0x1B);
									emitByte(0x24);
									emitByte(0x42);
									// reprocess cp in jis0208 state
								} else {
									emitByte(Std.int(ptr / 94) + 0x21);
									emitByte((ptr % 94) + 0x21);
									done = true;
								}
							}
						}

					case SHIFT_JIS:
						// §13.3.2 Shift_JIS encoder
						if (cp <= 0x80) {
							emitByte(cp);
						} else if (cp == 0x00A5) {
							emitByte(0x5C);
						} else if (cp == 0x203E) {
							emitByte(0x7E);
						} else if (cp >= 0xFF61 && cp <= 0xFF9F) {
							emitByte(cp - 0xFF61 + 0xA1);
						} else {
							var lookup = cp == 0x2212 ? 0xFF0D : cp;
							var ptr = sjisRev.get(lookup);
							if (ptr == null) {
								emitError(cp);
							} else {
								var lead = Std.int(ptr / 188);
								var leadOffset = lead < 0x1F ? 0x81 : 0xC1;
								var trail = ptr % 188;
								var offset = trail < 0x3F ? 0x40 : 0x41;
								emitByte(lead + leadOffset);
								emitByte(trail + offset);
							}
						}

					case EUC_KR:
						// §14.1.2 EUC-KR encoder
						if (cp <= 0x7F) {
							emitByte(cp);
						} else {
							var ptr = krRev.get(cp);
							if (ptr == null) {
								emitError(cp);
							} else {
								emitByte(Std.int(ptr / 190) + 0x81);
								emitByte((ptr % 190) + 0x41);
							}
						}

					case X_USER_DEFINED:
						// §15.1.2 x-user-defined encoder
						if (cp <= 0x7F) {
							emitByte(cp);
						} else if (cp >= 0xF780 && cp <= 0xF7FF) {
							emitByte(cp - 0xF780 + 0x80);
						} else {
							emitError(cp);
						}

					case _:
						emitError(cp);
				}
			}
		}

		// §13.2.2 ISO-2022-JP EOF flush: return to ASCII state if not already in ASCII.
		if (enc == ISO_2022_JP && isoState != ISO_ASCII) {
			emitByte(0x1B);
			emitByte(0x28);
			emitByte(0x42);
		}
	}
}
