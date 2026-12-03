package helder.web.fetch;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.web.encoding.TextDecoder;
import helder.web.fetch.Abortable.FetchError;
import helder.web.file.MimeType;
import helder.web.xhr.FormData;

// Internal Fetch body / data-URL / MIME-extraction codecs shared by Request,
// Response, and Fetch.
class BodyCodec {
	// WHATWG Infra §8: forgiving-base64 decode on isomorphic-decoded bytes.
	// Returns null on failure.
	public static function decodeForgivingBase64(input:Bytes):Null<Bytes> {
		var cleaned = new BytesBuffer();
		for (i in 0...input.length) {
			var b = input.get(i);
			if (b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20) continue;
			cleaned.addByte(b);
		}
		var data = cleaned.getBytes();
		var len = data.length;
		if (len % 4 == 0) {
			if (len > 0 && data.get(len - 1) == '='.code) {
				len--;
				if (len > 0 && data.get(len - 1) == '='.code) len--;
			}
		}
		if (len % 4 == 1) return null;

		var out = new BytesBuffer();
		var i = 0;
		while (i < len) {
			var rem = len - i;
			var v0 = base64Val(data.get(i));
			var v1 = base64Val(data.get(i + 1));
			if (v0 < 0 || v1 < 0) return null;
			if (rem >= 4) {
				var v2 = base64Val(data.get(i + 2));
				var v3 = base64Val(data.get(i + 3));
				if (v2 < 0 || v3 < 0) return null;
				out.addByte((v0 << 2) | (v1 >> 4));
				out.addByte(((v1 & 0x0F) << 4) | (v2 >> 2));
				out.addByte(((v2 & 0x03) << 6) | v3);
				i += 4;
			} else if (rem == 3) {
				var v2 = base64Val(data.get(i + 2));
				if (v2 < 0) return null;
				out.addByte((v0 << 2) | (v1 >> 4));
				out.addByte(((v1 & 0x0F) << 4) | (v2 >> 2));
				i += 3;
			} else {
				out.addByte((v0 << 2) | (v1 >> 4));
				i += 2;
			}
		}
		return out.getBytes();
	}

	static inline function base64Val(b:Int):Int {
		if (b >= 'A'.code && b <= 'Z'.code) return b - 'A'.code;
		if (b >= 'a'.code && b <= 'z'.code) return b - 'a'.code + 26;
		if (b >= '0'.code && b <= '9'.code) return b - '0'.code + 52;
		if (b == '+'.code) return 62;
		if (b == '/'.code) return 63;
		return -1;
	}

	// WHATWG Fetch §2.2.5: extract a MIME type from a header list.
	public static function extractMimeType(headers:Headers):Null<MimeType> {
		var raw = headers.get("content-type");
		if (raw == null) return null;
		var values = splitHeaderValue(raw);
		var charset:Null<String> = null;
		var essence:Null<String> = null;
		var mimeType:Null<MimeType> = null;
		for (v in values) {
			var parsed = MimeType.parse(v);
			if (parsed == null || parsed.essence == "*/*") continue;
			mimeType = parsed;
			if (mimeType.essence != essence) {
				charset = null;
				if (mimeType.hasParameter("charset")) charset = mimeType.getParameter("charset");
				essence = mimeType.essence;
			} else if (!mimeType.hasParameter("charset") && charset != null) {
				mimeType.parameterNames.push("charset");
				mimeType.parameters.set("charset", charset);
			}
		}
		return mimeType;
	}

	// WHATWG Fetch §2.2.2 "get, decode, and split" helper (splits on ',' outside
	// HTTP quoted strings, trimming HTTP whitespace around each item).
	public static function splitHeaderValue(input:String):Array<String> {
		var values:Array<String> = [];
		var pos = 0;
		var len = input.length;
		var value = new StringBuf();
		while (pos < len) {
			var c = StringTools.fastCodeAt(input, pos);
			if (c == '"'.code) {
				// Collect HTTP quoted string (keeping raw quotes/escapes).
				value.addChar('"'.code);
				pos++;
				while (pos < len) {
					var qc = StringTools.fastCodeAt(input, pos);
					value.addChar(qc);
					pos++;
					if (qc == '"'.code) break;
					if (qc == '\\'.code && pos < len) {
						value.addChar(StringTools.fastCodeAt(input, pos));
						pos++;
					}
				}
			} else if (c == ','.code) {
				values.push(trimHttpWhitespace(value.toString()));
				value = new StringBuf();
				pos++;
			} else {
				value.addChar(c);
				pos++;
			}
		}
		values.push(trimHttpWhitespace(value.toString()));
		return values;
	}

	public static function trimHttpWhitespace(s:String):String {
		var start = 0;
		var end = s.length;
		while (start < end && MimeType.isHttpWhitespace(StringTools.fastCodeAt(s, start)))
			start++;
		while (end > start && MimeType.isHttpWhitespace(StringTools.fastCodeAt(s, end - 1)))
			end--;
		return s.substr(start, end - start);
	}

	// WHATWG Fetch §5.2: package data as FormData.
	public static function parseFormData(bytes:Bytes, headers:Headers):FormData {
		var mimeType = extractMimeType(headers);
		if (mimeType == null) throw FetchError.typeError("Could not parse content as FormData.");
		var essence = mimeType.essence;
		if (essence == "multipart/form-data") {
			var boundary = mimeType.getParameter("boundary");
			if (boundary == null || boundary.length == 0)
				throw FetchError.typeError("Invalid multipart/form-data boundary.");
			return parseMultipart(bytes, boundary);
		}
		if (essence == "application/x-www-form-urlencoded") {
			return parseUrlEncoded(bytes);
		}
		throw FetchError.typeError('Unsupported FormData MIME type: $essence');
	}

	// WHATWG URL §5.1: application/x-www-form-urlencoded parser.
	public static function parseUrlEncoded(bytes:Bytes):FormData {
		var fd = new FormData();
		var decoder = new TextDecoder("utf-8", {ignoreBOM: true});
		var start = 0;
		var len = bytes.length;
		while (start < len) {
			var end = start;
			while (end < len && bytes.get(end) != '&'.code)
				end++;
			if (end > start) {
				var eq = -1;
				for (i in start...end) {
					if (bytes.get(i) == '='.code) {
						eq = i;
						break;
					}
				}
				var nameBytes:Bytes;
				var valBytes:Bytes;
				if (eq >= 0) {
					nameBytes = decodeFormComponent(bytes, start, eq);
					valBytes = decodeFormComponent(bytes, eq + 1, end);
				} else {
					nameBytes = decodeFormComponent(bytes, start, end);
					valBytes = Bytes.alloc(0);
				}
				fd.append(decoder.decode(nameBytes), decoder.decode(valBytes));
			}
			start = end + 1;
		}
		return fd;
	}

	static function decodeFormComponent(src:Bytes, start:Int, end:Int):Bytes {
		var out = new BytesBuffer();
		var i = start;
		while (i < end) {
			var b = src.get(i);
			if (b == '+'.code) {
				out.addByte(0x20);
				i++;
			} else if (b == '%'.code && i + 2 < end) {
				var hi = hexVal(src.get(i + 1));
				var lo = hexVal(src.get(i + 2));
				if (hi >= 0 && lo >= 0) {
					out.addByte((hi << 4) | lo);
					i += 3;
					continue;
				}
				out.addByte(b);
				i++;
			} else {
				out.addByte(b);
				i++;
			}
		}
		return out.getBytes();
	}

	// RFC 7578 / WHATWG Fetch multipart/form-data parser.
	public static function parseMultipart(bytes:Bytes, boundary:String):FormData {
		var dashBoundary = Bytes.ofString("--" + boundary);
		var bLen = dashBoundary.length;
		var len = bytes.length;

		// Locate first boundary at index 0 or after a CRLF preamble.
		var pos = -1;
		if (matchesAt(bytes, 0, dashBoundary)) {
			pos = 0;
		} else {
			var search = 0;
			while (search + 2 + bLen <= len) {
				if (bytes.get(search) == 0x0D && bytes.get(search + 1) == 0x0A && matchesAt(bytes, search + 2, dashBoundary)) {
					pos = search + 2;
					break;
				}
				search++;
			}
		}
		if (pos < 0) throw FetchError.typeError("Invalid multipart/form-data: missing opening boundary.");

		var fd = new FormData();
		var utf8 = new TextDecoder("utf-8", {ignoreBOM: true});
		var closed = false;

		while (pos < len) {
			pos += bLen;
			// Check for closing "--"
			if (pos + 2 <= len && bytes.get(pos) == '-'.code && bytes.get(pos + 1) == '-'.code) {
				pos += 2;
				// Optional transport padding (SP / HTAB) before CRLF or EOF.
				while (pos < len && (bytes.get(pos) == 0x20 || bytes.get(pos) == 0x09))
					pos++;
				if (pos == len || (pos + 2 <= len && bytes.get(pos) == 0x0D && bytes.get(pos + 1) == 0x0A)) {
					closed = true;
					break;
				}
				throw FetchError.typeError("Invalid multipart/form-data: malformed closing boundary.");
			}
			// Optional transport padding (SP / HTAB) followed by CRLF.
			while (pos < len && (bytes.get(pos) == 0x20 || bytes.get(pos) == 0x09))
				pos++;
			if (pos + 2 > len || bytes.get(pos) != 0x0D || bytes.get(pos + 1) != 0x0A)
				throw FetchError.typeError("Invalid multipart/form-data: expected CRLF after boundary.");
			pos += 2;

			// Parse part headers until empty line (CRLF).
			var contentDisposition:Null<String> = null;
			var contentType:Null<String> = null;
			var foundHeaderEnd = false;
			while (pos < len) {
				if (pos + 2 <= len && bytes.get(pos) == 0x0D && bytes.get(pos + 1) == 0x0A) {
					pos += 2;
					foundHeaderEnd = true;
					break;
				}
				var lineEnd = findCrlf(bytes, pos);
				if (lineEnd < 0) throw FetchError.typeError("Invalid multipart/form-data: unterminated header line.");
				var line = bytes.getString(pos, lineEnd - pos);
				pos = lineEnd + 2;
				var colon = line.indexOf(":");
				if (colon <= 0) throw FetchError.typeError("Invalid multipart/form-data: malformed part header.");
				var hName = MimeType.asciiLower(trimHttpWhitespace(line.substr(0, colon)));
				var hVal = trimHttpWhitespace(line.substr(colon + 1));
				if (hName == "content-disposition") {
					contentDisposition = hVal;
				} else if (hName == "content-type") {
					contentType = hVal;
				}
			}
			if (!foundHeaderEnd) throw FetchError.typeError("Invalid multipart/form-data: missing header terminator.");

			// Find next boundary preceded by CRLF.
			var bodyStart = pos;
			var nextBoundary = -1;
			var scan = pos;
			while (scan + 2 + bLen <= len) {
				if (bytes.get(scan) == 0x0D && bytes.get(scan + 1) == 0x0A && matchesAt(bytes, scan + 2, dashBoundary)) {
					var after = scan + 2 + bLen;
					if (isValidBoundaryTail(bytes, after)) {
						nextBoundary = scan;
						break;
					}
				}
				scan++;
			}
			if (nextBoundary < 0) throw FetchError.typeError("Invalid multipart/form-data: missing closing boundary.");

			var partLen = nextBoundary - bodyStart;
			var partBytes = Bytes.alloc(partLen);
			if (partLen > 0) partBytes.blit(0, bytes, bodyStart, partLen);

			if (contentDisposition == null) throw FetchError.typeError("Invalid multipart/form-data: missing Content-Disposition.");
			var disp = parseContentDisposition(contentDisposition);
			if (disp == null) throw FetchError.typeError("Invalid multipart/form-data: invalid Content-Disposition.");

			if (disp.filename != null) {
				var ct = contentType != null ? contentType : "text/plain";
				fd.appendBytes(disp.name, partBytes, disp.filename, ct);
			} else {
				fd.append(disp.name, utf8.decode(partBytes));
			}

			pos = nextBoundary + 2; // points at "--<boundary>"
		}

		if (!closed) throw FetchError.typeError("Invalid multipart/form-data: missing closing boundary.");
		return fd;
	}

	static function isValidBoundaryTail(bytes:Bytes, pos:Int):Bool {
		var len = bytes.length;
		if (pos + 2 <= len && bytes.get(pos) == '-'.code && bytes.get(pos + 1) == '-'.code) {
			var p = pos + 2;
			while (p < len && (bytes.get(p) == 0x20 || bytes.get(p) == 0x09))
				p++;
			return p == len || (p + 2 <= len && bytes.get(p) == 0x0D && bytes.get(p + 1) == 0x0A);
		}
		var p = pos;
		while (p < len && (bytes.get(p) == 0x20 || bytes.get(p) == 0x09))
			p++;
		return p + 2 <= len && bytes.get(p) == 0x0D && bytes.get(p + 1) == 0x0A;
	}

	static function parseContentDisposition(header:String):Null<{name:String, filename:Null<String>}> {
		var pos = 0;
		var len = header.length;
		var semi = header.indexOf(";");
		var dispType = MimeType.asciiLower(trimHttpWhitespace(semi < 0 ? header : header.substr(0, semi)));
		if (dispType != "form-data") return null;
		if (semi < 0) return null;
		pos = semi + 1;

		var name:Null<String> = null;
		var filename:Null<String> = null;
		while (pos < len) {
			while (pos < len && MimeType.isHttpWhitespace(StringTools.fastCodeAt(header, pos)))
				pos++;
			if (pos >= len) break;
			var pStart = pos;
			while (pos < len) {
				var c = StringTools.fastCodeAt(header, pos);
				if (c == '='.code || c == ';'.code) break;
				pos++;
			}
			var pName = MimeType.asciiLower(trimHttpWhitespace(header.substr(pStart, pos - pStart)));
			if (pos >= len || StringTools.fastCodeAt(header, pos) == ';'.code) {
				pos++;
				continue;
			}
			pos++; // skip '='
			while (pos < len && MimeType.isHttpWhitespace(StringTools.fastCodeAt(header, pos)))
				pos++;
			var pVal:String;
			if (pos < len && StringTools.fastCodeAt(header, pos) == '"'.code) {
				pos++;
				var buf = new StringBuf();
				while (pos < len) {
					var c = StringTools.fastCodeAt(header, pos);
					if (c == '"'.code) {
						pos++;
						break;
					}
					if (c == '\\'.code && pos + 1 < len) {
						pos++;
						buf.addChar(StringTools.fastCodeAt(header, pos));
						pos++;
					} else {
						buf.addChar(c);
						pos++;
					}
				}
				pVal = buf.toString();
				while (pos < len && StringTools.fastCodeAt(header, pos) != ';'.code)
					pos++;
			} else {
				var vStart = pos;
				while (pos < len && StringTools.fastCodeAt(header, pos) != ';'.code)
					pos++;
				pVal = trimHttpWhitespace(header.substr(vStart, pos - vStart));
			}
			if (pos < len && StringTools.fastCodeAt(header, pos) == ';'.code) pos++;

			if (pName == "name" && name == null) name = pVal;
			else if (pName == "filename" && filename == null) filename = pVal;
		}
		if (name == null) return null;
		return {name: name, filename: filename};
	}

	static function matchesAt(haystack:Bytes, offset:Int, needle:Bytes):Bool {
		if (offset + needle.length > haystack.length) return false;
		for (i in 0...needle.length) {
			if (haystack.get(offset + i) != needle.get(i)) return false;
		}
		return true;
	}

	static function findCrlf(bytes:Bytes, start:Int):Int {
		var limit = bytes.length - 1;
		for (i in start...limit) {
			if (bytes.get(i) == 0x0D && bytes.get(i + 1) == 0x0A) return i;
		}
		return -1;
	}

	static inline function hexVal(c:Int):Int {
		if (c >= '0'.code && c <= '9'.code) return c - '0'.code;
		if (c >= 'A'.code && c <= 'F'.code) return c - 'A'.code + 10;
		if (c >= 'a'.code && c <= 'f'.code) return c - 'a'.code + 10;
		return -1;
	}
}
