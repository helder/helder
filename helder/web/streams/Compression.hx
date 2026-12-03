package helder.web.streams;

import haxe.Exception;
import haxe.ds.Vector;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

enum abstract CompressionFormat(String) to String {
	var Gzip = "gzip";
	var Deflate = "deflate";
	var DeflateRaw = "deflate-raw";
}

class CompressionError extends Exception {
	public final name:String = "TypeError";

	public function new(message:String) {
		super(message);
	}
}

class Compression {
	public static function parseFormat(format:String):CompressionFormat {
		return switch format {
			case "gzip": Gzip;
			case "deflate": Deflate;
			case "deflate-raw": DeflateRaw;
			case _: throw new CompressionError('Unsupported compression format: "$format"');
		};
	}

	public static function compress(format:CompressionFormat, data:Bytes):Bytes {
		var c = new Compressor(format);
		var buf = new BytesBuffer();
		var a = c.write(data);
		if (a.length > 0) buf.addBytes(a, 0, a.length);
		var b = c.finish();
		if (b.length > 0) buf.addBytes(b, 0, b.length);
		return buf.getBytes();
	}

	public static function decompress(format:CompressionFormat, data:Bytes):Bytes {
		var d = new Decompressor(format);
		var buf = new BytesBuffer();
		var a = d.write(data);
		if (a.length > 0) buf.addBytes(a, 0, a.length);
		var b = d.finish();
		if (b.length > 0) buf.addBytes(b, 0, b.length);
		return buf.getBytes();
	}

	// Shared CRC-32 lookup table (IEEE 802.3 polynomial 0xEDB88320).
	static var crcTable:Null<Vector<Int>> = null;

	@:allow(helder.web.streams)
	static function getCrcTable():Vector<Int> {
		if (crcTable != null) return crcTable;
		var t = new Vector<Int>(256);
		for (i in 0...256) {
			var c = i;
			for (_ in 0...8)
				c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
			t[i] = c;
		}
		return crcTable = t;
	}

	@:allow(helder.web.streams)
	static inline function crcByte(crc:Int, b:Int, table:Vector<Int>):Int
		return table[(crc ^ b) & 0xFF] ^ (crc >>> 8);

	@:allow(helder.web.streams)
	static function crcUpdate(crc:Int, data:Bytes, offset:Int, length:Int):Int {
		var t = getCrcTable();
		var c = crc;
		var end = offset + length;
		var i = offset;
		while (i < end) {
			c = t[(c ^ data.get(i)) & 0xFF] ^ (c >>> 8);
			i++;
		}
		return c;
	}

	@:allow(helder.web.streams)
	static final LENGTH_BASE = [
		3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
	];

	@:allow(helder.web.streams)
	static final LENGTH_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];

	@:allow(helder.web.streams)
	static final DIST_BASE = [
		1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
	];

	@:allow(helder.web.streams)
	static final DIST_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
}

// Streaming DEFLATE / zlib / gzip compressor (RFC 1950/1951/1952).
// Uses fixed Huffman codes with a 32 KiB sliding window and hash-chain LZ77.
class Compressor {
	static inline var WINDOW = 32768;
	static inline var WMASK = WINDOW - 1;
	static inline var HASH_SIZE = 8192;
	static inline var HMASK = HASH_SIZE - 1;

	final format:CompressionFormat;
	var headerWritten:Bool = false;
	var blockOpen:Bool = false;
	var finished:Bool = false;

	var acc:Int = 0;
	var bitCount:Int = 0;

	var win:Null<Bytes> = null;
	var winPos:Int = 0;
	var head:Null<Vector<Int>> = null;
	var prev:Null<Vector<Int>> = null;

	var crc:Int = -1;
	var adlerA:Int = 1;
	var adlerB:Int = 0;
	var totalIn:Int = 0;

	public function new(format:CompressionFormat) {
		this.format = format;
	}

	public function write(data:Bytes, offset:Int = 0, length:Int = -1):Bytes {
		if (finished) throw new CompressionError("Compressor is already finished");
		if (length < 0) length = data.length - offset;
		var out = new BytesBuffer();
		if (!headerWritten) writeHeader(out);
		if (length <= 0) return out.getBytes();

		updateChecksums(data, offset, length);
		totalIn = (totalIn + length) | 0;

		if (win == null) {
			win = Bytes.alloc(WINDOW * 2);
			head = new Vector<Int>(HASH_SIZE);
			prev = new Vector<Int>(WINDOW);
			for (i in 0...HASH_SIZE) head[i] = -1;
			for (i in 0...WINDOW) prev[i] = -1;
		}
		if (!blockOpen) {
			writeBits(out, 0, 1); // BFINAL = 0
			writeBits(out, 1, 2); // BTYPE = 01 (fixed Huffman)
			blockOpen = true;
		}

		var srcPos = offset;
		var remaining = length;
		while (remaining > 0) {
			var chunk = remaining > WINDOW ? WINDOW : remaining;
			if (winPos + chunk > WINDOW * 2) slideWindow();
			var start = winPos;
			win.blit(start, data, srcPos, chunk);
			winPos = start + chunk;
			encodeRange(out, start, winPos);
			srcPos += chunk;
			remaining -= chunk;
		}
		return out.getBytes();
	}

	public function finish():Bytes {
		if (finished) return Bytes.alloc(0);
		finished = true;
		var out = new BytesBuffer();
		if (!headerWritten) writeHeader(out);
		if (blockOpen) {
			writeLiteral(out, 256);
			blockOpen = false;
		}
		// Final empty fixed-Huffman block: BFINAL=1, BTYPE=01, EOB=256.
		writeBits(out, 1, 1);
		writeBits(out, 1, 2);
		writeLiteral(out, 256);
		if (bitCount > 0) {
			out.addByte(acc & 0xFF);
			acc = 0;
			bitCount = 0;
		}
		switch format {
			case Gzip:
				var c = crc ^ -1;
				out.addByte(c & 0xFF);
				out.addByte((c >>> 8) & 0xFF);
				out.addByte((c >>> 16) & 0xFF);
				out.addByte((c >>> 24) & 0xFF);
				out.addByte(totalIn & 0xFF);
				out.addByte((totalIn >>> 8) & 0xFF);
				out.addByte((totalIn >>> 16) & 0xFF);
				out.addByte((totalIn >>> 24) & 0xFF);
			case Deflate:
				var a = (adlerB << 16) | adlerA;
				out.addByte((a >>> 24) & 0xFF);
				out.addByte((a >>> 16) & 0xFF);
				out.addByte((a >>> 8) & 0xFF);
				out.addByte(a & 0xFF);
			case DeflateRaw:
		}
		win = null;
		head = null;
		prev = null;
		return out.getBytes();
	}

	function writeHeader(out:BytesBuffer):Void {
		headerWritten = true;
		switch format {
			case Gzip:
				out.addByte(0x1F);
				out.addByte(0x8B);
				out.addByte(0x08);
				out.addByte(0x00);
				out.addByte(0x00);
				out.addByte(0x00);
				out.addByte(0x00);
				out.addByte(0x00);
				out.addByte(0x00);
				out.addByte(0xFF);
			case Deflate:
				out.addByte(0x78);
				out.addByte(0x01);
			case DeflateRaw:
		}
	}

	function updateChecksums(data:Bytes, offset:Int, length:Int):Void {
		switch format {
			case Gzip:
				crc = Compression.crcUpdate(crc, data, offset, length);
			case Deflate:
				var a = adlerA;
				var b = adlerB;
				var p = offset;
				var rem = length;
				while (rem > 0) {
					var run = rem > 3800 ? 3800 : rem;
					var end = p + run;
					while (p < end) {
						a += data.get(p++);
						b += a;
					}
					a %= 65521;
					b %= 65521;
					rem -= run;
				}
				adlerA = a;
				adlerB = b;
			case DeflateRaw:
		}
	}

	function slideWindow():Void {
		var keep = winPos - WINDOW;
		if (keep > 0) win.blit(0, win, WINDOW, keep);
		winPos = keep > 0 ? keep : 0;
		var h = head;
		for (i in 0...HASH_SIZE) {
			var v = h[i] - WINDOW;
			h[i] = v >= 0 ? v : -1;
		}
		var pr = prev;
		for (i in 0...WINDOW) {
			var v = pr[i] - WINDOW;
			pr[i] = v >= 0 ? v : -1;
		}
	}

	inline function hashAt(w:Bytes, i:Int):Int
		return ((w.get(i) << 8) ^ (w.get(i + 1) << 4) ^ w.get(i + 2)) & HMASK;

	inline function insertHash(w:Bytes, i:Int):Void {
		var h = hashAt(w, i);
		prev[i & WMASK] = head[h];
		head[h] = i;
	}

	function encodeRange(out:BytesBuffer, start:Int, end:Int):Void {
		var w = win;
		// Seed up to 2 boundary positions from the previous chunk that couldn't be hashed earlier.
		if (start >= 2 && start < end) insertHash(w, start - 2);
		if (start >= 1 && start + 1 < end) insertHash(w, start - 1);

		var i = start;
		while (i < end) {
			var bestLen = 0;
			var bestDist = 0;
			if (i + 2 < end) {
				var cand = head[hashAt(w, i)];
				var chain = 8;
				var max = end - i < 258 ? end - i : 258;
				while (cand >= 0 && i - cand <= WINDOW && chain-- > 0) {
					var l = 0;
					while (l < max && w.get(cand + l) == w.get(i + l)) l++;
					if (l > bestLen) {
						bestLen = l;
						bestDist = i - cand;
						if (l == max) break;
					}
					var p = prev[cand & WMASK];
					if (p >= cand) break;
					cand = p;
				}
			}
			if (bestLen >= 3) {
				writeLength(out, bestLen);
				writeDistance(out, bestDist);
				var matchEnd = i + bestLen;
				while (i < matchEnd) {
					if (i + 2 < end) insertHash(w, i);
					i++;
				}
			} else {
				writeLiteral(out, w.get(i));
				if (i + 2 < end) insertHash(w, i);
				i++;
			}
		}
	}

	inline function writeBits(out:BytesBuffer, v:Int, n:Int):Void {
		acc |= (v & ((1 << n) - 1)) << bitCount;
		bitCount += n;
		while (bitCount >= 8) {
			out.addByte(acc & 0xFF);
			acc >>>= 8;
			bitCount -= 8;
		}
	}

	inline function writeCode(out:BytesBuffer, c:Int, n:Int):Void {
		var r = 0;
		for (k in 0...n)
			r |= ((c >> k) & 1) << (n - 1 - k);
		writeBits(out, r, n);
	}

	function writeLiteral(out:BytesBuffer, v:Int):Void {
		if (v < 144) writeCode(out, 0x30 + v, 8);
		else if (v < 256) writeCode(out, 0x190 + v - 144, 9);
		else if (v < 280) writeCode(out, v - 256, 7);
		else writeCode(out, 0xC0 + v - 280, 8);
	}

	function writeLength(out:BytesBuffer, l:Int):Void {
		var k = 28;
		while (Compression.LENGTH_BASE[k] > l) k--;
		writeLiteral(out, 257 + k);
		var extra = Compression.LENGTH_EXTRA[k];
		if (extra > 0) writeBits(out, l - Compression.LENGTH_BASE[k], extra);
	}

	function writeDistance(out:BytesBuffer, d:Int):Void {
		var k = 29;
		while (Compression.DIST_BASE[k] > d) k--;
		writeCode(out, k, 5);
		var extra = Compression.DIST_EXTRA[k];
		if (extra > 0) writeBits(out, d - Compression.DIST_BASE[k], extra);
	}
}

private class HuffTable {
	public static inline var FAST_BITS = 9;
	public static inline var FAST_SIZE = 1 << FAST_BITS;
	public static inline var FAST_MASK = FAST_SIZE - 1;

	public final fast:Vector<Int> = new Vector<Int>(FAST_SIZE);
	public final counts:Vector<Int> = new Vector<Int>(16);
	public final symbols:Vector<Int>;
	public var maxLen:Int = 0;

	public function new(maxSymbols:Int) {
		symbols = new Vector<Int>(maxSymbols);
	}

	// mode: 0 = code lengths (must be complete), 1 = lit/len (complete or single len-1), 2 = dist (0, single len-1, or complete)
	public function build(lengths:Vector<Int>, start:Int, count:Int, mode:Int):Bool {
		for (i in 0...FAST_SIZE) fast[i] = 0;
		for (i in 0...16) counts[i] = 0;
		maxLen = 0;

		var numUsed = 0;
		for (i in 0...count) {
			var len = lengths[start + i];
			if (len > 0) {
				if (len > 15) return false;
				counts[len]++;
				numUsed++;
				if (len > maxLen) maxLen = len;
			}
		}

		if (numUsed == 0) {
			return mode == 2; // Only distance tree may be empty (literal-only blocks)
		}

		// Check for oversubscribed or incomplete Huffman tree (RFC 1951 / zlib inftrees).
		var left = 1;
		for (len in 1...16) {
			left <<= 1;
			left -= counts[len];
			if (left < 0) return false;
		}
		if (left > 0) {
			if (mode == 0) return false;
			if (maxLen != 1) return false;
		}

		var offsets = new Vector<Int>(16);
		var total = 0;
		for (len in 1...16) {
			offsets[len] = total;
			total += counts[len];
		}
		for (sym in 0...count) {
			var len = lengths[start + sym];
			if (len > 0) {
				symbols[offsets[len]] = sym;
				offsets[len]++;
			}
		}

		var code = 0;
		var symIdx = 0;
		for (len in 1...16) {
			var c = counts[len];
			for (_ in 0...c) {
				if (len <= FAST_BITS) {
					var rev = 0;
					var tmp = code;
					for (_ in 0...len) {
						rev = (rev << 1) | (tmp & 1);
						tmp >>>= 1;
					}
					var step = 1 << len;
					var entry = (len << 16) | symbols[symIdx];
					var j = rev;
					while (j < FAST_SIZE) {
						fast[j] = entry;
						j += step;
					}
				}
				code++;
				symIdx++;
			}
			code <<= 1;
		}
		return true;
	}

	// Non-destructive peek: returns (len << 16) | sym, -1 if more bits needed, -2 if invalid.
	public inline function peek(bitBuf:Int, bitCount:Int):Int {
		if (bitCount <= 0) return -1;
		var e = fast[bitBuf & FAST_MASK];
		if (e != 0) {
			var len = e >>> 16;
			return len <= bitCount ? e : -1;
		}
		return peekSlow(bitBuf, bitCount);
	}

	function peekSlow(bitBuf:Int, bitCount:Int):Int {
		var code = 0;
		var first = 0;
		var index = 0;
		var limit = maxLen;
		for (len in 1...limit + 1) {
			if (len > bitCount) return -1;
			code |= (bitBuf >>> (len - 1)) & 1;
			var count = counts[len];
			if (code - count < first) {
				return (len << 16) | symbols[index + (code - first)];
			}
			index += count;
			first = (first + count) << 1;
			code <<= 1;
		}
		return -2;
	}
}

// Streaming DEFLATE / zlib / gzip decompressor (RFC 1950/1951/1952) with strict
// W3C Compression Streams validation (corrupt streams, truncated input, trailing junk).
class Decompressor {
	static inline var WINDOW = 32768;
	static inline var WMASK = WINDOW - 1;

	static inline var S_ZLIB_HEADER = 0;
	static inline var S_GZIP_HEADER = 1;
	static inline var S_GZIP_EXTRA_LEN = 2;
	static inline var S_GZIP_EXTRA = 3;
	static inline var S_GZIP_NAME = 4;
	static inline var S_GZIP_COMMENT = 5;
	static inline var S_GZIP_FHCRC = 6;
	static inline var S_BLOCK_HEADER = 7;
	static inline var S_STORED_LEN = 8;
	static inline var S_STORED_NLEN = 9;
	static inline var S_STORED_DATA = 10;
	static inline var S_DYN_COUNTS = 11;
	static inline var S_DYN_CL_LENS = 12;
	static inline var S_DYN_LENS = 13;
	static inline var S_DYN_LENS_EXTRA = 14;
	static inline var S_LIT = 15;
	static inline var S_LEN_EXTRA = 16;
	static inline var S_DIST = 17;
	static inline var S_DIST_EXTRA = 18;
	static inline var S_ZLIB_TRAILER = 19;
	static inline var S_GZIP_TRAILER = 20;
	static inline var S_DONE = 21;
	static inline var S_ERROR = 22;

	static final CL_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

	static var fixedLitTable:Null<HuffTable> = null;
	static var fixedDistTable:Null<HuffTable> = null;

	static function ensureFixed():Void {
		if (fixedLitTable != null) return;
		var lens = new Vector<Int>(288);
		for (i in 0...288) lens[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
		var fl = new HuffTable(288);
		fl.build(lens, 0, 288, 1);
		var dlens = new Vector<Int>(32);
		for (i in 0...32) dlens[i] = 5;
		var fd = new HuffTable(32);
		fd.build(dlens, 0, 32, 2);
		fixedLitTable = fl;
		fixedDistTable = fd;
	}

	final format:CompressionFormat;
	var state:Int;
	public var pendingOutput:Null<Bytes> = null;

	// Bit buffer
	var bitBuf:Int = 0;
	var bitCount:Int = 0;

	// Header / trailer scratch
	final hdrBuf:Vector<Int> = new Vector<Int>(10);
	var hdrPos:Int = 0;
	var gzipFlags:Int = 0;
	var gzipExtraRem:Int = 0;
	var headerCrc:Int = -1;

	// Block state
	var bfinal:Bool = false;
	var storedLen:Int = 0;
	var hlit:Int = 0;
	var hdist:Int = 0;
	var hclen:Int = 0;
	var dynIdx:Int = 0;
	var dynTotal:Int = 0;
	var dynSym:Int = 0;
	final codeLens:Vector<Int> = new Vector<Int>(320);

	final clTable:HuffTable = new HuffTable(19);
	final dynLitTable:HuffTable = new HuffTable(288);
	final dynDistTable:HuffTable = new HuffTable(32);
	var curLit:Null<HuffTable> = null;
	var curDist:Null<HuffTable> = null;

	// Match state
	var matchLen:Int = 0;
	var matchLenBase:Int = 0;
	var matchDistBase:Int = 0;
	var extraNeed:Int = 0;

	// 32 KiB circular sliding window & checksums
	final win:Bytes = Bytes.alloc(WINDOW);
	var winPos:Int = 0;
	var windowFull:Bool = false;
	var crc:Int = -1;
	var adlerA:Int = 1;
	var adlerB:Int = 0;
	var totalOut:Int = 0;

	public function new(format:CompressionFormat) {
		this.format = format;
		this.state = switch format {
			case Gzip: S_GZIP_HEADER;
			case Deflate: S_ZLIB_HEADER;
			case DeflateRaw: S_BLOCK_HEADER;
		};
	}

	function fail(msg:String):Dynamic {
		state = S_ERROR;
		throw new CompressionError(msg);
	}

	inline function emitByte(out:BytesBuffer, b:Int):Void {
		out.addByte(b);
		win.set(winPos, b);
		winPos = (winPos + 1) & WMASK;
		if (winPos == 0) windowFull = true;
		totalOut = (totalOut + 1) | 0;
		switch format {
			case Gzip:
				crc = Compression.crcByte(crc, b, Compression.getCrcTable());
			case Deflate:
				adlerA += b;
				if (adlerA >= 65521) adlerA -= 65521;
				adlerB += adlerA;
				if (adlerB >= 65521) adlerB -= 65521;
			case DeflateRaw:
		}
	}

	function emitMatch(out:BytesBuffer, dist:Int, len:Int):Void {
		if (dist <= 0 || dist > WINDOW || (!windowFull && dist > winPos)) {
			fail("Invalid back-reference distance");
		}
		var src = (winPos - dist) & WMASK;
		var crcTbl = format == Gzip ? Compression.getCrcTable() : null;
		var w = win;
		var wp = winPos;
		var wf = windowFull;
		var c = crc;
		var aa = adlerA;
		var ab = adlerB;
		for (_ in 0...len) {
			var b = w.get(src);
			src = (src + 1) & WMASK;
			out.addByte(b);
			w.set(wp, b);
			wp = (wp + 1) & WMASK;
			if (wp == 0) wf = true;
			if (crcTbl != null) {
				c = crcTbl[(c ^ b) & 0xFF] ^ (c >>> 8);
			} else if (format == Deflate) {
				aa += b;
				if (aa >= 65521) aa -= 65521;
				ab += aa;
				if (ab >= 65521) ab -= 65521;
			}
		}
		winPos = wp;
		windowFull = wf;
		totalOut = (totalOut + len) | 0;
		crc = c;
		adlerA = aa;
		adlerB = ab;
	}

	inline function takeBits(n:Int):Int {
		var v = bitBuf & ((1 << n) - 1);
		bitBuf >>>= n;
		bitCount -= n;
		return v;
	}

	inline function alignByte():Void {
		var skip = bitCount & 7;
		if (skip > 0) {
			bitBuf >>>= skip;
			bitCount -= skip;
		}
	}

	public function write(data:Bytes, offset:Int = 0, length:Int = -1):Bytes {
		if (state == S_ERROR) throw new CompressionError("Decompressor is in an error state");
		if (length < 0) length = data.length - offset;
		if (length <= 0) return Bytes.alloc(0);

		var out = new BytesBuffer();
		var pos = offset;
		var end = offset + length;

		inline function refill():Void {
			while (bitCount <= 24 && pos < end) {
				bitBuf |= data.get(pos++) << bitCount;
				bitCount += 8;
			}
		}

		inline function nextByte():Int {
			if (bitCount >= 8) {
				var b = bitBuf & 0xFF;
				bitBuf >>>= 8;
				bitCount -= 8;
				return b;
			}
			return pos < end ? data.get(pos++) : -1;
		}

		while (true) {
			switch state {
				case S_ZLIB_HEADER:
					while (hdrPos < 2 && pos < end) hdrBuf[hdrPos++] = data.get(pos++);
					if (hdrPos < 2) break;
					var cmf = hdrBuf[0];
					var flg = hdrBuf[1];
					if ((cmf & 0x0F) != 8 || (cmf >>> 4) > 7 || ((cmf << 8) | flg) % 31 != 0 || (flg & 0x20) != 0) {
						fail("Invalid zlib header");
					}
					hdrPos = 0;
					state = S_BLOCK_HEADER;

				case S_GZIP_HEADER:
					var crcTbl = Compression.getCrcTable();
					while (hdrPos < 10 && pos < end) {
						var b = data.get(pos++);
						hdrBuf[hdrPos++] = b;
						headerCrc = Compression.crcByte(headerCrc, b, crcTbl);
					}
					if (hdrPos < 10) break;
					if (hdrBuf[0] != 0x1F || hdrBuf[1] != 0x8B || hdrBuf[2] != 8 || (hdrBuf[3] & 0xE0) != 0) {
						fail("Invalid gzip header");
					}
					gzipFlags = hdrBuf[3];
					hdrPos = 0;
					state = nextGzipHeaderState(S_GZIP_HEADER);

				case S_GZIP_EXTRA_LEN:
					var crcTbl = Compression.getCrcTable();
					while (hdrPos < 2 && pos < end) {
						var b = data.get(pos++);
						hdrBuf[hdrPos++] = b;
						headerCrc = Compression.crcByte(headerCrc, b, crcTbl);
					}
					if (hdrPos < 2) break;
					gzipExtraRem = hdrBuf[0] | (hdrBuf[1] << 8);
					hdrPos = 0;
					state = gzipExtraRem > 0 ? S_GZIP_EXTRA : nextGzipHeaderState(S_GZIP_EXTRA);

				case S_GZIP_EXTRA:
					var crcTbl = Compression.getCrcTable();
					while (gzipExtraRem > 0 && pos < end) {
						var b = data.get(pos++);
						headerCrc = Compression.crcByte(headerCrc, b, crcTbl);
						gzipExtraRem--;
					}
					if (gzipExtraRem > 0) break;
					state = nextGzipHeaderState(S_GZIP_EXTRA);

				case S_GZIP_NAME:
					var crcTbl = Compression.getCrcTable();
					var done = false;
					while (pos < end) {
						var b = data.get(pos++);
						headerCrc = Compression.crcByte(headerCrc, b, crcTbl);
						if (b == 0) {
							done = true;
							break;
						}
					}
					if (!done) break;
					state = nextGzipHeaderState(S_GZIP_NAME);

				case S_GZIP_COMMENT:
					var crcTbl = Compression.getCrcTable();
					var done = false;
					while (pos < end) {
						var b = data.get(pos++);
						headerCrc = Compression.crcByte(headerCrc, b, crcTbl);
						if (b == 0) {
							done = true;
							break;
						}
					}
					if (!done) break;
					state = nextGzipHeaderState(S_GZIP_COMMENT);

				case S_GZIP_FHCRC:
					while (hdrPos < 2 && pos < end) hdrBuf[hdrPos++] = data.get(pos++);
					if (hdrPos < 2) break;
					var want = hdrBuf[0] | (hdrBuf[1] << 8);
					var got = (headerCrc ^ -1) & 0xFFFF;
					if (want != got) fail("Invalid gzip header CRC16");
					hdrPos = 0;
					state = S_BLOCK_HEADER;

				case S_BLOCK_HEADER:
					refill();
					if (bitCount < 3) break;
					bfinal = takeBits(1) == 1;
					var btype = takeBits(2);
					if (btype == 0) {
						alignByte();
						state = S_STORED_LEN;
					} else if (btype == 1) {
						ensureFixed();
						curLit = fixedLitTable;
						curDist = fixedDistTable;
						state = S_LIT;
					} else if (btype == 2) {
						state = S_DYN_COUNTS;
					} else {
						fail("Invalid DEFLATE block type");
					}

				case S_STORED_LEN:
					refill();
					if (bitCount < 16) break;
					storedLen = takeBits(16);
					state = S_STORED_NLEN;

				case S_STORED_NLEN:
					refill();
					if (bitCount < 16) break;
					var nlen = takeBits(16);
					if ((storedLen ^ nlen) != 0xFFFF) fail("Invalid stored block length");
					if (storedLen == 0) {
						state = afterBlock();
					} else {
						state = S_STORED_DATA;
					}

				case S_STORED_DATA:
					while (storedLen > 0) {
						var b = nextByte();
						if (b < 0) break;
						emitByte(out, b);
						storedLen--;
					}
					if (storedLen > 0) break;
					state = afterBlock();

				case S_DYN_COUNTS:
					refill();
					if (bitCount < 14) break;
					hlit = takeBits(5) + 257;
					hdist = takeBits(5) + 1;
					hclen = takeBits(4) + 4;
					if (hlit > 286 || hdist > 30) fail("Invalid dynamic Huffman header counts");
					for (i in 0...19) codeLens[i] = 0;
					dynIdx = 0;
					state = S_DYN_CL_LENS;

				case S_DYN_CL_LENS:
					while (dynIdx < hclen) {
						refill();
						if (bitCount < 3) break;
						codeLens[CL_ORDER[dynIdx++]] = takeBits(3);
					}
					if (dynIdx < hclen) break;
					if (!clTable.build(codeLens, 0, 19, 0)) fail("Invalid code length Huffman tree");
					dynIdx = 0;
					dynTotal = hlit + hdist;
					state = S_DYN_LENS;

				case S_DYN_LENS:
					var needMore = false;
					while (dynIdx < dynTotal) {
						refill();
						var e = clTable.peek(bitBuf, bitCount);
						if (e == -1) {
							needMore = true;
							break;
						}
						if (e == -2) fail("Invalid code length symbol");
						var len = e >>> 16;
						var sym = e & 0xFFFF;
						bitBuf >>>= len;
						bitCount -= len;
						if (sym < 16) {
							codeLens[dynIdx++] = sym;
						} else {
							dynSym = sym;
							state = S_DYN_LENS_EXTRA;
							break;
						}
					}
					if (needMore) break;
					if (state == S_DYN_LENS_EXTRA) continue;
					if (codeLens[256] == 0) fail("Missing end-of-block symbol in literal/length tree");
					if (!dynLitTable.build(codeLens, 0, hlit, 1)) fail("Invalid literal/length Huffman tree");
					if (!dynDistTable.build(codeLens, hlit, hdist, 2)) fail("Invalid distance Huffman tree");
					curLit = dynLitTable;
					curDist = dynDistTable;
					state = S_LIT;

				case S_DYN_LENS_EXTRA:
					var bits = dynSym == 16 ? 2 : dynSym == 17 ? 3 : 7;
					refill();
					if (bitCount < bits) break;
					var rep = (dynSym == 18 ? 11 : 3) + takeBits(bits);
					var val = 0;
					if (dynSym == 16) {
						if (dynIdx == 0) fail("Invalid repeat code length at start");
						val = codeLens[dynIdx - 1];
					}
					if (dynIdx + rep > dynTotal) fail("Code length repeat exceeds table size");
					for (_ in 0...rep) codeLens[dynIdx++] = val;
					state = S_DYN_LENS;

				case S_LIT:
					var lit = curLit;
					var needMore = false;
					while (state == S_LIT) {
						refill();
						var e = lit.peek(bitBuf, bitCount);
						if (e == -1) {
							needMore = true;
							break;
						}
						if (e == -2) fail("Invalid literal/length Huffman code");
						var len = e >>> 16;
						var sym = e & 0xFFFF;
						bitBuf >>>= len;
						bitCount -= len;
						if (sym < 256) {
							emitByte(out, sym);
						} else if (sym == 256) {
							state = afterBlock();
						} else if (sym <= 285) {
							var k = sym - 257;
							matchLenBase = Compression.LENGTH_BASE[k];
							extraNeed = Compression.LENGTH_EXTRA[k];
							if (extraNeed == 0) {
								matchLen = matchLenBase;
								state = S_DIST;
							} else {
								state = S_LEN_EXTRA;
							}
						} else {
							fail("Invalid literal/length symbol");
						}
					}
					if (needMore) break;

				case S_LEN_EXTRA:
					refill();
					if (bitCount < extraNeed) break;
					matchLen = matchLenBase + takeBits(extraNeed);
					state = S_DIST;

				case S_DIST:
					if (curDist.maxLen == 0) fail("Invalid distance code");
					refill();
					var e = curDist.peek(bitBuf, bitCount);
					if (e == -1) break;
					if (e == -2) fail("Invalid distance Huffman code");
					var len = e >>> 16;
					var d = e & 0xFFFF;
					bitBuf >>>= len;
					bitCount -= len;
					if (d >= 30) fail("Invalid distance symbol");
					matchDistBase = Compression.DIST_BASE[d];
					extraNeed = Compression.DIST_EXTRA[d];
					if (extraNeed == 0) {
						emitMatch(out, matchDistBase, matchLen);
						state = S_LIT;
					} else {
						state = S_DIST_EXTRA;
					}

				case S_DIST_EXTRA:
					refill();
					if (bitCount < extraNeed) break;
					var dist = matchDistBase + takeBits(extraNeed);
					emitMatch(out, dist, matchLen);
					state = S_LIT;

				case S_ZLIB_TRAILER:
					while (hdrPos < 4) {
						var b = nextByte();
						if (b < 0) break;
						hdrBuf[hdrPos++] = b;
					}
					if (hdrPos < 4) break;
					var want = (hdrBuf[0] << 24) | (hdrBuf[1] << 16) | (hdrBuf[2] << 8) | hdrBuf[3];
					var got = (adlerB << 16) | adlerA;
					if (want != got) fail("Zlib Adler-32 checksum mismatch");
					hdrPos = 0;
					state = S_DONE;

				case S_GZIP_TRAILER:
					while (hdrPos < 8) {
						var b = nextByte();
						if (b < 0) break;
						hdrBuf[hdrPos++] = b;
					}
					if (hdrPos < 8) break;
					var wantCrc = hdrBuf[0] | (hdrBuf[1] << 8) | (hdrBuf[2] << 16) | (hdrBuf[3] << 24);
					var wantSize = hdrBuf[4] | (hdrBuf[5] << 8) | (hdrBuf[6] << 16) | (hdrBuf[7] << 24);
					if (wantCrc != (crc ^ -1)) fail("Gzip CRC-32 checksum mismatch");
					if (wantSize != totalOut) fail("Gzip ISIZE mismatch");
					hdrPos = 0;
					state = S_DONE;

				case S_DONE:
					if (bitCount >= 8 || pos < end) {
						var partial = out.getBytes();
						if (partial.length > 0) pendingOutput = partial;
						fail("Trailing data after end of compressed stream");
					}
					break;

				case _:
					break;
			}
		}

		return out.getBytes();
	}

	public function finish():Bytes {
		if (state == S_ERROR) throw new CompressionError("Decompressor is in an error state");
		if (state != S_DONE) fail("Unexpected end of compressed stream");
		if (bitCount >= 8) fail("Trailing data after end of compressed stream");
		return Bytes.alloc(0);
	}

	function nextGzipHeaderState(after:Int):Int {
		if (after < S_GZIP_EXTRA_LEN && (gzipFlags & 0x04) != 0) return S_GZIP_EXTRA_LEN;
		if (after < S_GZIP_NAME && (gzipFlags & 0x08) != 0) return S_GZIP_NAME;
		if (after < S_GZIP_COMMENT && (gzipFlags & 0x10) != 0) return S_GZIP_COMMENT;
		if (after < S_GZIP_FHCRC && (gzipFlags & 0x02) != 0) return S_GZIP_FHCRC;
		return S_BLOCK_HEADER;
	}

	function afterBlock():Int {
		if (!bfinal) return S_BLOCK_HEADER;
		alignByte();
		hdrPos = 0;
		return switch format {
			case Gzip: S_GZIP_TRAILER;
			case Deflate: S_ZLIB_TRAILER;
			case DeflateRaw: S_DONE;
		};
	}
}
