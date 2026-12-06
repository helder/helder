package helder.web.encoding;

import haxe.ds.Vector;
import haxe.io.Bytes;
import helder.web.encoding.Encodings;
#if (target.name == "hxmc")
import hxmc.simd.U8x16;
#end

typedef TextDecoderOptions = {
	var ?fatal:Bool;
	var ?ignoreBOM:Bool;
}

typedef TextDecodeOptions = {
	var ?stream:Bool;
}

// WHATWG Encoding Standard §7.2: stateful streaming TextDecoder supporting all
// 39 TextDecoder encodings (plus internal support for replacement), exact BOM
// handling across stream boundaries, and fatal/replacement error modes.
class TextDecoder {
	static inline var EOF = -1;

	// Step return codes
	static inline var RES_CONTINUE = 0;
	static inline var RES_ERROR = 1;
	static inline var RES_FINISHED = 2;

	// ISO-2022-JP decoder states (§12.2.1)
	static inline var ISO_ASCII = 0;
	static inline var ISO_ROMAN = 1;
	static inline var ISO_KATAKANA = 2;
	static inline var ISO_LEAD = 3;
	static inline var ISO_TRAIL = 4;
	static inline var ISO_ESC_START = 5;
	static inline var ISO_ESC = 6;

	public final encoding:String;
	public final fatal:Bool;
	public final ignoreBOM:Bool;

	final enc:Encoding;
	final isUtf:Bool;
	var doNotFlush:Bool = false;
	var bomSeen:Bool = false;

	// Stateful decoder fields (reset between non-streaming sequences)
	var utf8CodePoint:Int = 0;
	var utf8BytesSeen:Int = 0;
	var utf8BytesNeeded:Int = 0;
	var utf8Lower:Int = 0x80;
	var utf8Upper:Int = 0xbf;

	var lead:Int = 0;
	var gbSecond:Int = 0;
	var gbThird:Int = 0;
	var eucJpJis0212:Bool = false;

	var isoState:Int = ISO_ASCII;
	var isoOutputState:Int = ISO_ASCII;
	var isoOutputFlag:Bool = false;

	var utf16LeadByte:Int = -1;
	var utf16LeadSurrogate:Int = -1;

	var replacementErrorReturned:Bool = false;

	// Pushback stack (LIFO; max 3 bytes + optional EOF)
	final pb:Vector<Int> = new Vector<Int>(4);
	var pbLen:Int = 0;

	// Output state for the current decode() call
	var out:Null<StringBuf> = null;
	var localBomSeen:Bool = false;

	public function new(label:String = "utf-8", ?options:TextDecoderOptions, @:noCompletion ?internalEnc:Null<Encoding>) {
		var resolved:Null<Encoding> = internalEnc;
		if (resolved == null) {
			resolved = Encodings.fromLabel(label);
			if (resolved == null || resolved == REPLACEMENT) {
				throw EncodingError.rangeError('The encoding label provided ("$label") is invalid.');
			}
		}
		this.enc = resolved;
		this.encoding = Encodings.name(resolved);
		this.fatal = options != null && options.fatal == true;
		this.ignoreBOM = options != null && options.ignoreBOM == true;
		this.isUtf = Encodings.isUtf(resolved);
	}

	// Internal factory allowing all 40 WHATWG encodings including replacement.
	@:noCompletion public static function forEncoding(enc:Encoding, fatal:Bool = false, ignoreBOM:Bool = false):TextDecoder {
		return new TextDecoder("utf-8", {fatal: fatal, ignoreBOM: ignoreBOM}, enc);
	}

	function resetDecoder():Void {
		utf8CodePoint = 0;
		utf8BytesSeen = 0;
		utf8BytesNeeded = 0;
		utf8Lower = 0x80;
		utf8Upper = 0xbf;
		lead = 0;
		gbSecond = 0;
		gbThird = 0;
		eucJpJis0212 = false;
		isoState = ISO_ASCII;
		isoOutputState = ISO_ASCII;
		isoOutputFlag = false;
		utf16LeadByte = -1;
		utf16LeadSurrogate = -1;
		replacementErrorReturned = false;
		pbLen = 0;
	}

	public function decode(?input:Bytes, ?options:TextDecodeOptions):String {
		var stream = options != null && options.stream == true;
		var len = input != null ? input.length : 0;
		return decodeRange(input, 0, len, stream);
	}

	public function decodeRange(input:Null<Bytes>, offset:Int, length:Int, stream:Bool = false):String {
		if (!doNotFlush) {
			resetDecoder();
			bomSeen = false;
		}
		doNotFlush = stream;

		var pos = offset;
		var end = input != null && length > 0 ? offset + length : offset;

		// Whole-buffer pure-ASCII fast path for UTF-8 (avoids StringBuf entirely)
		if (enc == UTF_8 && utf8BytesNeeded == 0 && input != null && pos < end) {
			if (!bomSeen && !ignoreBOM) {
				if (pos + 3 <= end && input.get(pos) == 0xEF && input.get(pos + 1) == 0xBB && input.get(pos + 2) == 0xBF) {
					pos += 3;
					bomSeen = true;
				} else if (input.get(pos) < 0x80) {
					bomSeen = true;
				}
			}
			if (bomSeen || ignoreBOM) {
				var asciiEnd = scanAscii(input, pos, end);
				if (asciiEnd == end) {
					return pos == end ? "" : input.getString(pos, end - pos);
				}
				var buf = new StringBuf();
				if (asciiEnd > pos) {
					buf.add(input.getString(pos, asciiEnd - pos));
					pos = asciiEnd;
				}
				return decodeSlow(input, pos, end, stream, buf);
			}
		}

		return decodeSlow(input, pos, end, stream, new StringBuf());
	}

	function decodeSlow(input:Null<Bytes>, pos:Int, end:Int, stream:Bool, buf:StringBuf):String {
		out = buf;
		localBomSeen = bomSeen;
		pbLen = 0;

		var eofSent = false;

		var singleTable:Null<Vector<Int>> = Encodings.isSingleByte(enc) ? Tables.singleByte(Encodings.singleByteTableIndex(enc)) : null;

		try {
			while (true) {
				var item:Int;
				if (pbLen > 0) {
					item = pb[--pbLen];
				} else if (input != null && pos < end) {
					// SIMD / SWAR fast path for ASCII runs in UTF-8, single-byte, and x-user-defined encodings
					if ((enc == UTF_8 && utf8BytesNeeded == 0 && (localBomSeen || ignoreBOM)) || singleTable != null || enc == X_USER_DEFINED) {
						var asciiEnd = scanAscii(input, pos, end);
						if (asciiEnd > pos) {
							buf.add(input.getString(pos, asciiEnd - pos));
							pos = asciiEnd;
							continue;
						}
					}
					item = input.get(pos++);
				} else if (stream) {
					break;
				} else if (!eofSent) {
					eofSent = true;
					item = EOF;
				} else {
					break;
				}

				var res = if (singleTable != null) {
					stepSingleByte(item, singleTable);
				} else {
					switch enc {
						case UTF_8: stepUtf8(item);
						case GBK | GB18030: stepGb18030(item);
						case BIG5: stepBig5(item);
						case EUC_JP: stepEucJp(item);
						case ISO_2022_JP: stepIso2022Jp(item);
						case SHIFT_JIS: stepShiftJis(item);
						case EUC_KR: stepEucKr(item);
						case UTF_16BE: stepUtf16(item, true);
						case UTF_16LE: stepUtf16(item, false);
						case X_USER_DEFINED: stepUserDefined(item);
						case REPLACEMENT: stepReplacement(item);
						case _: RES_FINISHED;
					}
				};

				if (res == RES_FINISHED) {
					break;
				} else if (res == RES_ERROR) {
					if (fatal) {
						out = null;
						pbLen = 0;
						resetDecoder();
						bomSeen = false;
						doNotFlush = false;
						throw EncodingError.typeError("The encoded data was not valid for encoding " + encoding);
					}
					emit(0xfffd);
				}
			}
		} catch (e:Dynamic) {
			out = null;
			pbLen = 0;
			throw e;
		}

		bomSeen = localBomSeen;
		out = null;
		return buf.toString();
	}

	static inline function ctz16(m:Int):Int {
		var k = 0;
		if ((m & 0xFF) == 0) {
			m >>>= 8;
			k += 8;
		}
		if ((m & 0x0F) == 0) {
			m >>>= 4;
			k += 4;
		}
		if ((m & 0x03) == 0) {
			m >>>= 2;
			k += 2;
		}
		if ((m & 0x01) == 0) k += 1;
		return k;
	}

	// Scan forward from `pos` up to `end` while bytes are pure ASCII (< 0x80),
	// using 16-byte SIMD on hxmc and 4-byte SWAR otherwise.
	static function scanAscii(b:Bytes, pos:Int, end:Int):Int {
		var p = pos;
		#if (target.name == "hxmc")
		while (p + 16 <= end) {
			var m = U8x16.load(b, p).bitmask();
			if (m != 0) return p + ctz16(m);
			p += 16;
		}
		#end
		while (p + 4 <= end) {
			if ((b.getInt32(p) & 0x80808080) != 0) break;
			p += 4;
		}
		while (p < end) {
			if (b.get(p) >= 0x80) return p;
			p++;
		}
		return p;
	}

	inline function pushBack(b:Int):Void {
		pb[pbLen++] = b;
	}

	function emit(cp:Int):Void {
		if (isUtf && !ignoreBOM && !localBomSeen) {
			localBomSeen = true;
			if (cp == 0xfeff) return;
		}
		var b = out;
		if (b != null) {
			if (cp <= 0xffff) {
				b.addChar(cp);
			} else {
				var v = cp - 0x10000;
				b.addChar(0xd800 + (v >> 10));
				b.addChar(0xdc00 + (v & 0x3ff));
			}
		}
	}

	// ---- §8.1.1 UTF-8 decoder

	function stepUtf8(byte:Int):Int {
		if (byte == EOF) {
			if (utf8BytesNeeded != 0) {
				utf8BytesNeeded = 0;
				utf8BytesSeen = 0;
				utf8CodePoint = 0;
				utf8Lower = 0x80;
				utf8Upper = 0xbf;
				return RES_ERROR;
			}
			return RES_FINISHED;
		}
		if (utf8BytesNeeded == 0) {
			if (byte <= 0x7f) {
				emit(byte);
				return RES_CONTINUE;
			}
			if (byte >= 0xc2 && byte <= 0xdf) {
				utf8BytesNeeded = 1;
				utf8CodePoint = byte & 0x1f;
				return RES_CONTINUE;
			}
			if (byte >= 0xe0 && byte <= 0xef) {
				if (byte == 0xe0) utf8Lower = 0xa0;
				if (byte == 0xed) utf8Upper = 0x9f;
				utf8BytesNeeded = 2;
				utf8CodePoint = byte & 0x0f;
				return RES_CONTINUE;
			}
			if (byte >= 0xf0 && byte <= 0xf4) {
				if (byte == 0xf0) utf8Lower = 0x90;
				if (byte == 0xf4) utf8Upper = 0x8f;
				utf8BytesNeeded = 3;
				utf8CodePoint = byte & 0x07;
				return RES_CONTINUE;
			}
			return RES_ERROR;
		}
		if (byte < utf8Lower || byte > utf8Upper) {
			utf8CodePoint = 0;
			utf8BytesNeeded = 0;
			utf8BytesSeen = 0;
			utf8Lower = 0x80;
			utf8Upper = 0xbf;
			pushBack(byte);
			return RES_ERROR;
		}
		utf8Lower = 0x80;
		utf8Upper = 0xbf;
		utf8CodePoint = (utf8CodePoint << 6) | (byte & 0x3f);
		utf8BytesSeen++;
		if (utf8BytesSeen != utf8BytesNeeded) return RES_CONTINUE;
		var cp = utf8CodePoint;
		utf8CodePoint = 0;
		utf8BytesNeeded = 0;
		utf8BytesSeen = 0;
		emit(cp);
		return RES_CONTINUE;
	}

	// ---- §9.1 Single-byte decoder

	function stepSingleByte(byte:Int, table:Vector<Int>):Int {
		if (byte == EOF) return RES_FINISHED;
		if (byte <= 0x7f) {
			emit(byte);
			return RES_CONTINUE;
		}
		var cp = table[byte - 0x80];
		if (cp == 0) return RES_ERROR;
		emit(cp);
		return RES_CONTINUE;
	}

	// ---- §10.1.1 & §10.2.1 GBK / gb18030 decoder

	function stepGb18030(byte:Int):Int {
		if (byte == EOF) {
			if (lead == 0 && gbSecond == 0 && gbThird == 0) return RES_FINISHED;
			lead = 0;
			gbSecond = 0;
			gbThird = 0;
			return RES_ERROR;
		}
		if (gbThird != 0) {
			if (byte < 0x30 || byte > 0x39) {
				pushBack(byte);
				pushBack(gbThird);
				pushBack(gbSecond);
				lead = 0;
				gbSecond = 0;
				gbThird = 0;
				return RES_ERROR;
			}
			var pointer = ((lead - 0x81) * 10 + (gbSecond - 0x30)) * 126 + (gbThird - 0x81);
			pointer = pointer * 10 + (byte - 0x30);
			lead = 0;
			gbSecond = 0;
			gbThird = 0;
			var cp = Tables.gb18030RangesCodePoint(pointer);
			if (cp < 0) return RES_ERROR;
			emit(cp);
			return RES_CONTINUE;
		}
		if (gbSecond != 0) {
			if (byte >= 0x81 && byte <= 0xfe) {
				gbThird = byte;
				return RES_CONTINUE;
			}
			pushBack(byte);
			pushBack(gbSecond);
			lead = 0;
			gbSecond = 0;
			return RES_ERROR;
		}
		if (lead != 0) {
			if (byte >= 0x30 && byte <= 0x39) {
				gbSecond = byte;
				return RES_CONTINUE;
			}
			var l = lead;
			lead = 0;
			var offset = byte < 0x7f ? 0x40 : 0x41;
			var pointer = -1;
			if ((byte >= 0x40 && byte <= 0x7e) || (byte >= 0x80 && byte <= 0xfe)) {
				pointer = (l - 0x81) * 190 + (byte - offset);
			}
			var tbl = Tables.gb18030();
			var cp = pointer >= 0 && pointer < tbl.length ? tbl[pointer] : 0;
			if (cp != 0) {
				emit(cp);
				return RES_CONTINUE;
			}
			if (byte <= 0x7f) pushBack(byte);
			return RES_ERROR;
		}
		if (byte <= 0x7f) {
			emit(byte);
			return RES_CONTINUE;
		}
		if (byte == 0x80) {
			emit(0x20ac);
			return RES_CONTINUE;
		}
		if (byte >= 0x81 && byte <= 0xfe) {
			lead = byte;
			return RES_CONTINUE;
		}
		return RES_ERROR;
	}

	// ---- §11.1.1 Big5 decoder

	function stepBig5(byte:Int):Int {
		if (byte == EOF) {
			if (lead != 0) {
				lead = 0;
				return RES_ERROR;
			}
			return RES_FINISHED;
		}
		if (lead != 0) {
			var l = lead;
			lead = 0;
			var offset = byte < 0x7f ? 0x40 : 0x62;
			var pointer = -1;
			if ((byte >= 0x40 && byte <= 0x7e) || (byte >= 0xa1 && byte <= 0xfe)) {
				pointer = (l - 0x81) * 157 + (byte - offset);
			}
			switch pointer {
				case 1133:
					emit(0x00ca);
					emit(0x0304);
					return RES_CONTINUE;
				case 1135:
					emit(0x00ca);
					emit(0x030c);
					return RES_CONTINUE;
				case 1164:
					emit(0x00ea);
					emit(0x0304);
					return RES_CONTINUE;
				case 1166:
					emit(0x00ea);
					emit(0x030c);
					return RES_CONTINUE;
				case _:
			}
			var tbl = Tables.big5();
			var cp = pointer >= 0 && pointer < tbl.length ? tbl[pointer] : 0;
			if (cp != 0) {
				emit(cp);
				return RES_CONTINUE;
			}
			if (byte <= 0x7f) pushBack(byte);
			return RES_ERROR;
		}
		if (byte <= 0x7f) {
			emit(byte);
			return RES_CONTINUE;
		}
		if (byte >= 0x81 && byte <= 0xfe) {
			lead = byte;
			return RES_CONTINUE;
		}
		return RES_ERROR;
	}

	// ---- §12.1.1 EUC-JP decoder

	function stepEucJp(byte:Int):Int {
		if (byte == EOF) {
			if (lead != 0) {
				lead = 0;
				eucJpJis0212 = false;
				return RES_ERROR;
			}
			return RES_FINISHED;
		}
		if (lead == 0x8e && byte >= 0xa1 && byte <= 0xdf) {
			lead = 0;
			emit(0xff61 - 0xa1 + byte);
			return RES_CONTINUE;
		}
		if (lead == 0x8f && byte >= 0xa1 && byte <= 0xfe) {
			eucJpJis0212 = true;
			lead = byte;
			return RES_CONTINUE;
		}
		if (lead != 0) {
			var l = lead;
			lead = 0;
			var cp = 0;
			if (l >= 0xa1 && l <= 0xfe && byte >= 0xa1 && byte <= 0xfe) {
				var pointer = (l - 0xa1) * 94 + (byte - 0xa1);
				var tbl = eucJpJis0212 ? Tables.jis0212() : Tables.jis0208();
				cp = pointer < tbl.length ? tbl[pointer] : 0;
			}
			eucJpJis0212 = false;
			if (cp != 0) {
				emit(cp);
				return RES_CONTINUE;
			}
			if (byte <= 0x7f) pushBack(byte);
			return RES_ERROR;
		}
		if (byte <= 0x7f) {
			emit(byte);
			return RES_CONTINUE;
		}
		if (byte == 0x8e || byte == 0x8f || (byte >= 0xa1 && byte <= 0xfe)) {
			lead = byte;
			return RES_CONTINUE;
		}
		return RES_ERROR;
	}

	// ---- §12.2.1 ISO-2022-JP decoder

	function stepIso2022Jp(byte:Int):Int {
		return switch isoState {
			case ISO_ASCII:
				if (byte == 0x1b) {
					isoState = ISO_ESC_START;
					RES_CONTINUE;
				} else if (byte >= 0x00 && byte <= 0x7f && byte != 0x0e && byte != 0x0f) {
					isoOutputFlag = false;
					emit(byte);
					RES_CONTINUE;
				} else if (byte == EOF) {
					RES_FINISHED;
				} else {
					isoOutputFlag = false;
					RES_ERROR;
				}

			case ISO_ROMAN:
				if (byte == 0x1b) {
					isoState = ISO_ESC_START;
					RES_CONTINUE;
				} else if (byte == 0x5c) {
					isoOutputFlag = false;
					emit(0x00a5);
					RES_CONTINUE;
				} else if (byte == 0x7e) {
					isoOutputFlag = false;
					emit(0x203e);
					RES_CONTINUE;
				} else if (byte >= 0x00 && byte <= 0x7f && byte != 0x0e && byte != 0x0f) {
					isoOutputFlag = false;
					emit(byte);
					RES_CONTINUE;
				} else if (byte == EOF) {
					RES_FINISHED;
				} else {
					isoOutputFlag = false;
					RES_ERROR;
				}

			case ISO_KATAKANA:
				if (byte == 0x1b) {
					isoState = ISO_ESC_START;
					RES_CONTINUE;
				} else if (byte >= 0x21 && byte <= 0x5f) {
					isoOutputFlag = false;
					emit(0xff61 - 0x21 + byte);
					RES_CONTINUE;
				} else if (byte == EOF) {
					RES_FINISHED;
				} else {
					isoOutputFlag = false;
					RES_ERROR;
				}

			case ISO_LEAD:
				if (byte == 0x1b) {
					isoState = ISO_ESC_START;
					RES_CONTINUE;
				} else if (byte >= 0x21 && byte <= 0x7e) {
					isoOutputFlag = false;
					lead = byte;
					isoState = ISO_TRAIL;
					RES_CONTINUE;
				} else if (byte == EOF) {
					RES_FINISHED;
				} else {
					isoOutputFlag = false;
					RES_ERROR;
				}

			case ISO_TRAIL:
				if (byte == 0x1b) {
					isoState = ISO_ESC_START;
					RES_ERROR;
				} else if (byte >= 0x21 && byte <= 0x7e) {
					isoState = ISO_LEAD;
					var pointer = (lead - 0x21) * 94 + (byte - 0x21);
					var tbl = Tables.jis0208();
					var cp = pointer < tbl.length ? tbl[pointer] : 0;
					if (cp == 0) RES_ERROR else {
						emit(cp);
						RES_CONTINUE;
					}
				} else if (byte == EOF) {
					isoState = ISO_LEAD;
					pushBack(EOF);
					RES_ERROR;
				} else {
					isoState = ISO_LEAD;
					RES_ERROR;
				}

			case ISO_ESC_START:
				if (byte == 0x24 || byte == 0x28) {
					lead = byte;
					isoState = ISO_ESC;
					RES_CONTINUE;
				} else {
					pushBack(byte);
					isoOutputFlag = false;
					isoState = isoOutputState;
					RES_ERROR;
				}

			case ISO_ESC:
				var l = lead;
				lead = 0;
				var nextState = -1;
				if (l == 0x28 && byte == 0x42) nextState = ISO_ASCII;
				else if (l == 0x28 && byte == 0x4a) nextState = ISO_ROMAN;
				else if (l == 0x28 && byte == 0x49) nextState = ISO_KATAKANA;
				else if (l == 0x24 && (byte == 0x40 || byte == 0x42)) nextState = ISO_LEAD;
				if (nextState != -1) {
					isoState = nextState;
					isoOutputState = nextState;
					var wasSet = isoOutputFlag;
					isoOutputFlag = true;
					wasSet ? RES_ERROR : RES_CONTINUE;
				} else {
					pushBack(byte);
					pushBack(l);
					isoOutputFlag = false;
					isoState = isoOutputState;
					RES_ERROR;
				}

			case _:
				RES_FINISHED;
		}
	}

	// ---- §12.3.1 Shift_JIS decoder

	function stepShiftJis(byte:Int):Int {
		if (byte == EOF) {
			if (lead != 0) {
				lead = 0;
				return RES_ERROR;
			}
			return RES_FINISHED;
		}
		if (lead != 0) {
			var l = lead;
			lead = 0;
			var offset = byte < 0x7f ? 0x40 : 0x41;
			var leadOffset = l < 0xa0 ? 0x81 : 0xc1;
			var pointer = -1;
			if ((byte >= 0x40 && byte <= 0x7e) || (byte >= 0x80 && byte <= 0xfc)) {
				pointer = (l - leadOffset) * 188 + (byte - offset);
			}
			if (pointer >= 8836 && pointer <= 10715) {
				emit(0xe000 - 8836 + pointer);
				return RES_CONTINUE;
			}
			var tbl = Tables.jis0208();
			var cp = pointer >= 0 && pointer < tbl.length ? tbl[pointer] : 0;
			if (cp != 0) {
				emit(cp);
				return RES_CONTINUE;
			}
			if (byte <= 0x7f) pushBack(byte);
			return RES_ERROR;
		}
		if (byte <= 0x80) {
			emit(byte);
			return RES_CONTINUE;
		}
		if (byte >= 0xa1 && byte <= 0xdf) {
			emit(0xff61 - 0xa1 + byte);
			return RES_CONTINUE;
		}
		if ((byte >= 0x81 && byte <= 0x9f) || (byte >= 0xe0 && byte <= 0xfc)) {
			lead = byte;
			return RES_CONTINUE;
		}
		return RES_ERROR;
	}

	// ---- §13.1.1 EUC-KR decoder

	function stepEucKr(byte:Int):Int {
		if (byte == EOF) {
			if (lead != 0) {
				lead = 0;
				return RES_ERROR;
			}
			return RES_FINISHED;
		}
		if (lead != 0) {
			var l = lead;
			lead = 0;
			var pointer = -1;
			if (byte >= 0x41 && byte <= 0xfe) {
				pointer = (l - 0x81) * 190 + (byte - 0x41);
			}
			var tbl = Tables.eucKr();
			var cp = pointer >= 0 && pointer < tbl.length ? tbl[pointer] : 0;
			if (cp != 0) {
				emit(cp);
				return RES_CONTINUE;
			}
			if (byte <= 0x7f) pushBack(byte);
			return RES_ERROR;
		}
		if (byte <= 0x7f) {
			emit(byte);
			return RES_CONTINUE;
		}
		if (byte >= 0x81 && byte <= 0xfe) {
			lead = byte;
			return RES_CONTINUE;
		}
		return RES_ERROR;
	}

	// ---- §14.2.1 & §14.3.1 UTF-16BE / UTF-16LE decoder

	function stepUtf16(byte:Int, be:Bool):Int {
		if (byte == EOF) {
			if (utf16LeadByte != -1 || utf16LeadSurrogate != -1) {
				utf16LeadByte = -1;
				utf16LeadSurrogate = -1;
				return RES_ERROR;
			}
			return RES_FINISHED;
		}
		if (utf16LeadByte == -1) {
			utf16LeadByte = byte;
			return RES_CONTINUE;
		}
		var codeUnit = be ? ((utf16LeadByte << 8) | byte) : ((byte << 8) | utf16LeadByte);
		utf16LeadByte = -1;
		if (utf16LeadSurrogate != -1) {
			var ls = utf16LeadSurrogate;
			utf16LeadSurrogate = -1;
			if (codeUnit >= 0xdc00 && codeUnit <= 0xdfff) {
				emit(0x10000 + ((ls - 0xd800) << 10) + (codeUnit - 0xdc00));
				return RES_CONTINUE;
			}
			var b1 = codeUnit >> 8;
			var b2 = codeUnit & 0xff;
			if (be) {
				pushBack(b2);
				pushBack(b1);
			} else {
				pushBack(b1);
				pushBack(b2);
			}
			return RES_ERROR;
		}
		if (codeUnit >= 0xd800 && codeUnit <= 0xdbff) {
			utf16LeadSurrogate = codeUnit;
			return RES_CONTINUE;
		}
		if (codeUnit >= 0xdc00 && codeUnit <= 0xdfff) {
			return RES_ERROR;
		}
		emit(codeUnit);
		return RES_CONTINUE;
	}

	// ---- §14.4.1 x-user-defined decoder

	function stepUserDefined(byte:Int):Int {
		if (byte == EOF) return RES_FINISHED;
		if (byte <= 0x7f) {
			emit(byte);
		} else {
			emit(0xf780 + byte - 0x80);
		}
		return RES_CONTINUE;
	}

	// ---- §14.1.1 replacement decoder

	function stepReplacement(byte:Int):Int {
		if (byte == EOF) return RES_FINISHED;
		if (!replacementErrorReturned) {
			replacementErrorReturned = true;
			return RES_ERROR;
		}
		return RES_FINISHED;
	}
}
