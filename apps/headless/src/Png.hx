import haxe.io.Bytes;
import helder.core.jobs.Spread;
import helder.engine.ui.draw.soft.SoftCanvas;
import hxmc.I64;
import hxmc.unsafe.*;

// A frame as an opaque PNG, its pixels read where they were drawn: bands of
// rows (None filter, fused Adler-32) deflated in parallel with a 3-byte
// 2-slot + 2D-neighbor LZ77 matcher and per-band Dynamic Huffman codes, each
// an IDAT chunk of its own ending on a byte (a sync flush).
@:hxmc.unsafe(gc)
@:access(helder.engine.ui.draw.soft.SoftCanvas)
class Png {
	static inline var ROWS = 64;
	static inline var MOD = 65521;

	// (the context: the pixels, the tables, each band's output and what it made)
	static inline var PIXELS = 0;
	static inline var TABLES = 8;
	static inline var WIDTH = 16;
	static inline var HEIGHT = 20;
	static inline var STRIDE = 24;
	static inline var BANDS = 32;
	static inline var BAND = 24;

	// (tables layout: CRC-32 [0..1024), len sym/extra [1024..2064), dist small [2064..4112), dist large [4112..5136), clen order [5136..5155))
	static inline var CRCS = 0;
	static inline var LEN_TBL = 1024;
	static inline var DIST_SMALL = 2064;
	static inline var DIST_LARGE = 4112;
	static inline var CLEN_ORDER = 5136;
	static inline var TABLES_SIZE = 5168;
	static var tables = Ptr.nil();

	public static function encode(c:SoftCanvas, x:Int, y:Int, w:Int, h:Int):Bytes {
		c.paint();
		if (tables.isNull()) build();
		var bands = Math.ceil(h / ROWS);
		var ctx = LibC.malloc((BANDS + BAND * bands : I64));
		Mem.setPtr(ctx, PIXELS, c.pixels.add(4 * (c.width * y + x)));
		Mem.setPtr(ctx, TABLES, tables);
		Mem.setI32(ctx, WIDTH, w);
		Mem.setI32(ctx, HEIGHT, h);
		Mem.setI32(ctx, STRIDE, 4 * c.width);
		Spread.run(Callback.addr(band), ctx, bands);
		var size = 8 + 25 + 18 + 12, a = 1, b = 0;
		for (i in 0...bands) {
			var r = ctx.add(BANDS + BAND * i), n = Mem.getI32(r, 12);
			size += Mem.getI32(r, 8);
			// (Adler-32 of the bands one after the other)
			b = ((((a + MOD - 1) % MOD : I64) * (n % MOD) + b + Mem.getI32(r, 20)) % MOD).toInt();
			a = (a + Mem.getI32(r, 16) + MOD - 1) % MOD;
		}
		var out = Bytes.alloc(size), p = LibC.malloc((64 : I64)), at = 0;
		function put(n:Int) {
			BytesPtr.copyIn(out, at, p, n);
			at += n;
		}
		be(p, 0, 0x89504E47);
		be(p, 4, 0x0D0A1A0A);
		be(p, 8, 13);
		be(p, 12, 0x49484452);
		be(p, 16, w);
		be(p, 20, h);
		be(p, 24, 0x08020000);
		Mem.setI8(p, 28, 0);
		be(p, 29, crc(tables, p.add(12), 17));
		put(33);
		for (i in 0...bands) {
			var r = ctx.add(BANDS + BAND * i), q = Mem.getPtr(r, 0), n = Mem.getI32(r, 8);
			BytesPtr.copyIn(out, at, q, n);
			at += n;
			LibC.free(q);
		}
		// (the last block, empty, and the checksum)
		be(p, 0, 6);
		be(p, 4, 0x49444154);
		Mem.setI8(p, 8, 3);
		Mem.setI8(p, 9, 0);
		be(p, 10, b << 16 | a);
		be(p, 14, crc(tables, p.add(4), 10));
		put(18);
		be(p, 0, 0);
		be(p, 4, 0x49454E44);
		be(p, 8, crc(tables, p.add(4), 4));
		put(12);
		LibC.free(p);
		LibC.free(ctx);
		return out;
	}

	static function build() {
		var t = LibC.malloc((TABLES_SIZE : I64));
		for (i in 0...256) {
			var c = i;
			for (_ in 0...8) c = c & 1 != 0 ? (c >>> 1) ^ 0xEDB88320 : c >>> 1;
			Mem.setI32(t, CRCS + 4 * i, c);
		}
		// (length 3..258 -> (sym << 16) | (extraBits << 8) | extraVal)
		for (l in 3...259) {
			var extra = 0, base = l - 3;
			if (l < 258) while ((base >> extra) >= 8) extra++;
			var sym = l == 258 ? 285 : extra == 0 ? 257 + base : 257 + 4 * extra + (base >> extra);
			var eb = l == 258 ? 0 : extra;
			var ev = l == 258 ? 0 : base & ((1 << extra) - 1);
			Mem.setI32(t, LEN_TBL + 4 * l, (sym << 16) | (eb << 8) | ev);
		}
		// (distance d = dist - 1: small 0..511 -> (sym << 16) | (extraBits << 8) | baseOffset; large (d >> 7) 0..255 -> (sym << 16) | (extraBits << 8))
		var distBase = [
			0, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192,
			256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, 16384, 24576
		];
		var distExtra = [
			0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
			7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
		];
		for (d in 0...512) {
			var sym = 29;
			while (sym > 0 && d < distBase[sym]) sym--;
			Mem.setI32(t, DIST_SMALL + 4 * d, (sym << 16) | (distExtra[sym] << 8) | (d - distBase[sym]));
		}
		for (hi in 0...256) {
			var d = hi << 7;
			var sym = 29;
			while (sym > 0 && d < distBase[sym]) sym--;
			Mem.setI32(t, DIST_LARGE + 4 * hi, (sym << 16) | (distExtra[sym] << 8));
		}
		var order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
		for (i in 0...19) Mem.setI8(t, CLEN_ORDER + i, order[i]);
		tables = t;
	}

	@:hxmc.unsafe static inline function be(p:Ptr, at:Int, v:Int) {
		Mem.setI8(p, at, v >>> 24);
		Mem.setI8(p, at + 1, v >>> 16);
		Mem.setI8(p, at + 2, v >>> 8);
		Mem.setI8(p, at + 3, v);
	}

	@:hxmc.unsafe static inline function crc(t:Ptr, p:Ptr, n:Int):Int {
		var c = -1;
		for (i in 0...n) c = Mem.getI32(t, CRCS + 4 * ((c ^ Mem.getU8(p, i)) & 255)) ^ (c >>> 8);
		return ~c;
	}

	@:hxmc.callback @:hxmc.unsafe static function band(ctx:Ptr, i:Int):Int {
		var src = Mem.getPtr(ctx, PIXELS), t = Mem.getPtr(ctx, TABLES), w = Mem.getI32(ctx, WIDTH), h = Mem.getI32(ctx, HEIGHT), stride = Mem.getI32(ctx, STRIDE);
		var y0 = i * ROWS, y1 = y0 + ROWS < h ? y0 + ROWS : h, rowStride = 3 * w + 1, n = rowStride * (y1 - y0);
		// (a few bytes past the end: matches are compared by words)
		var raw = LibC.malloc((n + 16 : I64)), o = raw, a = 1, b = 0;
		Mem.setI64(raw, n, 0);
		Mem.setI64(raw, n + 8, 0);
		// (copy RGBA -> RGB with None filter and fuse Adler-32 in one pass; reduce mod 65521 every 900 pixels <= 2701 bytes)
		var pending = 0;
		for (y in y0...y1) {
			var p = src.add(stride * y);
			Mem.setI8(o, 0, 0);
			o = o.add(1);
			b += a;
			pending++;
			var x = 0;
			while (x < w) {
				var chunk = w - x;
				var room = 900 - pending;
				if (chunk > room) chunk = room;
				var end = x + chunk;
				while (x < end) {
					var v = Mem.getI32(p, 0);
					Mem.setI16(o, 0, v);
					Mem.setI8(o, 2, v >> 16);
					a += v & 255;
					b += a;
					a += (v >> 8) & 255;
					b += a;
					a += (v >> 16) & 255;
					b += a;
					o = o.add(3);
					p = p.add(4);
					x++;
				}
				pending += chunk;
				if (pending >= 900) {
					a %= MOD;
					b %= MOD;
					pending = 0;
				}
			}
		}
		a %= MOD;
		b %= MOD;
		var out = LibC.malloc((n + (n >> 3) + 1024 : I64)), size = deflate(raw, n, rowStride, out, i == 0, t);
		LibC.free(raw);
		var r = ctx.add(BANDS + BAND * i);
		Mem.setPtr(r, 0, out);
		Mem.setI32(r, 8, size);
		Mem.setI32(r, 12, n);
		Mem.setI32(r, 16, a);
		Mem.setI32(r, 20, b);
		return 0;
	}

	@:hxmc.unsafe static inline function reverseBits(c:Int, n:Int):Int {
		var r = 0;
		for (k in 0...n) r |= ((c >> k) & 1) << (n - 1 - k);
		return r;
	}

	// Build canonical length-limited Huffman codes: freqs[0..nSyms) -> lens[0..nSyms) and codes[0..nSyms) (bit-reversed)
	@:hxmc.unsafe static function buildHuffman(freqs:Ptr, lens:Ptr, codes:Ptr, nSyms:Int, maxBits:Int, scratch:Ptr) {
		LibC.memset(lens, 0, nSyms);
		// (scratch layout: sym[286] at 0, freq[286] at 1144, left[286] at 2288, right[286] at 3432, nfreq[286] at 4576, depth[572] at 5720, blCount[16] at 8008, nextCode[16] at 8072)
		var syms = scratch;
		var sfreq = scratch.add(1144);
		var left = scratch.add(2288);
		var right = scratch.add(3432);
		var nfreq = scratch.add(4576);
		var depth = scratch.add(5720);
		var blCount = scratch.add(8008);
		var nextCode = scratch.add(8072);
		var m = 0;
		for (s in 0...nSyms) {
			var f = Mem.getI32(freqs, 4 * s);
			if (f > 0) {
				Mem.setI32(syms, 4 * m, s);
				Mem.setI32(sfreq, 4 * m, f);
				m++;
			}
		}
		if (m == 0) {
			Mem.setI8(lens, 0, 1);
			Mem.setI32(codes, 0, 0);
			return;
		}
		if (m == 1) {
			var s = Mem.getI32(syms, 0);
			Mem.setI8(lens, s, 1);
			Mem.setI32(codes, 4 * s, 0);
			return;
		}
		// (shell sort leaves ascending by frequency)
		var gap = m >> 1;
		while (gap > 0) {
			for (i in gap...m) {
				var tf = Mem.getI32(sfreq, 4 * i), ts = Mem.getI32(syms, 4 * i), j = i;
				while (j >= gap && Mem.getI32(sfreq, 4 * (j - gap)) > tf) {
					Mem.setI32(sfreq, 4 * j, Mem.getI32(sfreq, 4 * (j - gap)));
					Mem.setI32(syms, 4 * j, Mem.getI32(syms, 4 * (j - gap)));
					j -= gap;
				}
				Mem.setI32(sfreq, 4 * j, tf);
				Mem.setI32(syms, 4 * j, ts);
			}
			gap >>= 1;
		}
		// (two-queue Huffman tree construction)
		var li = 0, ni = 0, nc = 0;
		while (nc < m - 1) {
			var aIdx = 0, aFreq = 0;
			if (li < m && (ni >= nc || Mem.getI32(sfreq, 4 * li) <= Mem.getI32(nfreq, 4 * ni))) {
				aIdx = li;
				aFreq = Mem.getI32(sfreq, 4 * li);
				li++;
			} else {
				aIdx = m + ni;
				aFreq = Mem.getI32(nfreq, 4 * ni);
				ni++;
			}
			var bIdx = 0, bFreq = 0;
			if (li < m && (ni >= nc || Mem.getI32(sfreq, 4 * li) <= Mem.getI32(nfreq, 4 * ni))) {
				bIdx = li;
				bFreq = Mem.getI32(sfreq, 4 * li);
				li++;
			} else {
				bIdx = m + ni;
				bFreq = Mem.getI32(nfreq, 4 * ni);
				ni++;
			}
			Mem.setI32(left, 4 * nc, aIdx);
			Mem.setI32(right, 4 * nc, bIdx);
			Mem.setI32(nfreq, 4 * nc, aFreq + bFreq);
			nc++;
		}
		// (compute depths top-down from root nc - 1)
		Mem.setI32(depth, 4 * (m + nc - 1), 0);
		var k = nc - 1;
		while (k >= 0) {
			var d = Mem.getI32(depth, 4 * (m + k)) + 1;
			Mem.setI32(depth, 4 * Mem.getI32(left, 4 * k), d);
			Mem.setI32(depth, 4 * Mem.getI32(right, 4 * k), d);
			k--;
		}
		// (clamp to maxBits and restore Kraft sum == 1 << maxBits if needed)
		var overflow = false;
		for (i in 0...m) {
			if (Mem.getI32(depth, 4 * i) > maxBits) {
				Mem.setI32(depth, 4 * i, maxBits);
				overflow = true;
			}
		}
		if (overflow) {
			var target = 1 << maxBits, kraft = 0;
			for (i in 0...m) kraft += 1 << (maxBits - Mem.getI32(depth, 4 * i));
			while (kraft > target) {
				var idx = 0;
				while (idx < m && Mem.getI32(depth, 4 * idx) >= maxBits) idx++;
				var d = Mem.getI32(depth, 4 * idx) + 1;
				Mem.setI32(depth, 4 * idx, d);
				kraft -= 1 << (maxBits - d);
			}
			while (kraft < target) {
				var idx = m - 1;
				while (idx >= 0) {
					var d = Mem.getI32(depth, 4 * idx);
					if (d > 1) {
						var add = 1 << (maxBits - d);
						if (kraft + add <= target) {
							Mem.setI32(depth, 4 * idx, d - 1);
							kraft += add;
							break;
						}
					}
					idx--;
				}
			}
		}
		// (canonical bit-reversed codes)
		LibC.memset(blCount, 0, 64);
		for (i in 0...m) {
			var d = Mem.getI32(depth, 4 * i);
			Mem.setI8(lens, Mem.getI32(syms, 4 * i), d);
			Mem.setI32(blCount, 4 * d, Mem.getI32(blCount, 4 * d) + 1);
		}
		var code = 0;
		Mem.setI32(nextCode, 0, 0);
		for (bits in 1...maxBits + 1) {
			code = (code + Mem.getI32(blCount, 4 * (bits - 1))) << 1;
			Mem.setI32(nextCode, 4 * bits, code);
		}
		for (s in 0...nSyms) {
			var d = Mem.getU8(lens, s);
			if (d > 0) {
				var c = Mem.getI32(nextCode, 4 * d);
				Mem.setI32(nextCode, 4 * d, c + 1);
				Mem.setI32(codes, 4 * s, reverseBits(c, d));
			}
		}
	}

	// the chunk of raw's n bytes written at out, its length
	@:hxmc.unsafe static function deflate(raw:Ptr, n:Int, rowStride:Int, out:Ptr, first:Bool, t:Ptr):Int {
		// (2-slot 3-byte hash table: 4096 buckets * 2 slots * 4 bytes = 32768 bytes, L1-resident)
		var heads = LibC.malloc((32768 : I64));
		LibC.memset(heads, 255, 32768);
		// (tokens: up to n ints; plus freq/len/code/scratch tables)
		var toks = LibC.malloc((4 * (n + 1) : I64));
		var meta = LibC.malloc((12288 : I64));
		LibC.memset(meta, 0, 12288);
		var litFreq = meta; // 286 * 4 = 1144
		var distFreq = meta.add(1152); // 30 * 4 = 120
		var litLens = meta.add(1280); // 286 bytes
		var distLens = meta.add(1568); // 30 bytes
		var litCodes = meta.add(1600); // 286 * 4 = 1144
		var distCodes = meta.add(2752); // 30 * 4 = 120
		var clenFreq = meta.add(2880); // 19 * 4 = 76
		var clenLens = meta.add(2960); // 19 bytes
		var clenCodes = meta.add(2984); // 19 * 4 = 76
		var huffScratch = meta.add(3072); // 8192 bytes

		// Pass 1: 3-byte 2-slot + 2D-neighbor LZ77 into toks + count frequencies
		var i = 0, tokCount = 0;
		var canRow = rowStride <= 32765;
		while (i < n) {
			var bestLen = 0, bestDist = 0;
			if (i + 3 <= n) {
				var at = raw.add(i);
				var v3 = Mem.getI32(at, 0) & 0xFFFFFF;
				var h = ((v3 * -1640531535) >>> 20) & 4095;
				var slot = heads.add(h << 3);
				var p0 = Mem.getI32(slot, 0), p1 = Mem.getI32(slot, 4);
				Mem.setI32(slot, 0, i);
				if (p0 != i - 3) Mem.setI32(slot, 4, p0);
				var max = n - i < 258 ? n - i : 258;
				inline function tryPos(pos:Int) {
					if (pos >= 0 && i - pos <= 32768) {
						var q = raw.add(pos);
						if ((Mem.getI32(q, 0) & 0xFFFFFF) == v3) {
							var l = 3;
							while (l + 8 <= max && Mem.getI64(at, l) == Mem.getI64(q, l)) l += 8;
							while (l < max && Mem.getU8(at, l) == Mem.getU8(q, l)) l++;
							if (l > bestLen) {
								bestLen = l;
								bestDist = i - pos;
							}
						}
					}
				}
				tryPos(p0);
				if (bestLen < 64) {
					tryPos(p1);
					if (canRow && bestLen < 64 && i >= rowStride) {
						tryPos(i - rowStride);
						if (bestLen < 64) tryPos(i - rowStride + 3);
						if (bestLen < 64) tryPos(i - rowStride - 3);
					}
				}
			}
			if (bestLen >= 3) {
				var d = bestDist - 1;
				Mem.setI32(toks, 4 * tokCount++, (1 << 30) | ((bestLen - 3) << 16) | d);
				var lSym = Mem.getI32(t, LEN_TBL + 4 * bestLen) >> 16;
				Mem.setI32(litFreq, 4 * lSym, Mem.getI32(litFreq, 4 * lSym) + 1);
				var dSym = (d < 512 ? Mem.getI32(t, DIST_SMALL + 4 * d) : Mem.getI32(t, DIST_LARGE + 4 * (d >> 7))) >> 16;
				Mem.setI32(distFreq, 4 * dSym, Mem.getI32(distFreq, 4 * dSym) + 1);
				// (insert next byte if match is short so we don't miss nearby pixel alignments)
				if (bestLen <= 6 && i + 4 <= n) {
					var v1 = Mem.getI32(raw.add(i + 1), 0) & 0xFFFFFF;
					var s1 = heads.add((((v1 * -1640531535) >>> 20) & 4095) << 3);
					var prev0 = Mem.getI32(s1, 0);
					if (prev0 != i - 2) Mem.setI32(s1, 4, prev0);
					Mem.setI32(s1, 0, i + 1);
				}
				i += bestLen;
			} else {
				var lit = Mem.getU8(raw, i);
				Mem.setI32(toks, 4 * tokCount++, lit);
				Mem.setI32(litFreq, 4 * lit, Mem.getI32(litFreq, 4 * lit) + 1);
				i++;
			}
		}
		LibC.free(heads);
		Mem.setI32(litFreq, 4 * 256, 1); // EOB

		// Build canonical Huffman codes for lit/len and dist
		buildHuffman(litFreq, litLens, litCodes, 286, 15, huffScratch);
		buildHuffman(distFreq, distLens, distCodes, 30, 15, huffScratch);

		var nLit = 286;
		while (nLit > 257 && Mem.getU8(litLens, nLit - 1) == 0) nLit--;
		var nDist = 30;
		while (nDist > 1 && Mem.getU8(distLens, nDist - 1) == 0) nDist--;

		// RLE-encode combined litLens + distLens into clenOps (at most 316 bytes: sym in low byte, extra in high byte)
		var allLens = huffScratch; // 316 bytes
		for (k in 0...nLit) Mem.setI8(allLens, k, Mem.getU8(litLens, k));
		for (k in 0...nDist) Mem.setI8(allLens, nLit + k, Mem.getU8(distLens, k));
		var totalLens = nLit + nDist;
		var clenOps = huffScratch.add(512); // up to 316 * 2 bytes
		var opCount = 0, ci = 0;
		while (ci < totalLens) {
			var cur = Mem.getU8(allLens, ci), run = 1;
			while (ci + run < totalLens && Mem.getU8(allLens, ci + run) == cur) run++;
			ci += run;
			if (cur == 0) {
				while (run >= 11) {
					var take = run > 138 ? 138 : run;
					Mem.setI16(clenOps, 2 * opCount++, 18 | ((take - 11) << 8));
					Mem.setI32(clenFreq, 4 * 18, Mem.getI32(clenFreq, 4 * 18) + 1);
					run -= take;
				}
				if (run >= 3) {
					Mem.setI16(clenOps, 2 * opCount++, 17 | ((run - 3) << 8));
					Mem.setI32(clenFreq, 4 * 17, Mem.getI32(clenFreq, 4 * 17) + 1);
					run = 0;
				}
				while (run > 0) {
					Mem.setI16(clenOps, 2 * opCount++, 0);
					Mem.setI32(clenFreq, 0, Mem.getI32(clenFreq, 0) + 1);
					run--;
				}
			} else {
				Mem.setI16(clenOps, 2 * opCount++, cur);
				Mem.setI32(clenFreq, 4 * cur, Mem.getI32(clenFreq, 4 * cur) + 1);
				run--;
				while (run >= 3) {
					var take = run > 6 ? 6 : run;
					Mem.setI16(clenOps, 2 * opCount++, 16 | ((take - 3) << 8));
					Mem.setI32(clenFreq, 4 * 16, Mem.getI32(clenFreq, 4 * 16) + 1);
					run -= take;
				}
				while (run > 0) {
					Mem.setI16(clenOps, 2 * opCount++, cur);
					Mem.setI32(clenFreq, 4 * cur, Mem.getI32(clenFreq, 4 * cur) + 1);
					run--;
				}
			}
		}

		// Save clenOps before reusing huffScratch for buildHuffman
		var savedOps = LibC.malloc((2 * opCount + 4 : I64));
		LibC.memcpy(savedOps, clenOps, 2 * opCount);
		buildHuffman(clenFreq, clenLens, clenCodes, 19, 7, huffScratch);
		var nClen = 19;
		while (nClen > 4 && Mem.getU8(clenLens, Mem.getU8(t, CLEN_ORDER + nClen - 1)) == 0) nClen--;

		// Pass 2: emit Dynamic Huffman block
		var o = out.add(8), acc:I64 = 0, count = 0;
		if (first) {
			Mem.setI8(o, 0, 0x78);
			Mem.setI8(o, 1, 1);
			o = o.add(2);
		}
		inline function bits(v:Int, c:Int) {
			acc = acc | ((v : I64) << count);
			count += c;
			if (count >= 32) {
				Mem.setI32(o, 0, acc.toInt());
				o = o.add(4);
				acc = acc >>> 32;
				count -= 32;
			}
		}
		// (not the last block, dynamic Huffman codes: BFINAL=0, BTYPE=2 -> 0b100 = 4)
		bits(4, 3);
		bits(nLit - 257, 5);
		bits(nDist - 1, 5);
		bits(nClen - 4, 4);
		for (k in 0...nClen) bits(Mem.getU8(clenLens, Mem.getU8(t, CLEN_ORDER + k)), 3);
		for (k in 0...opCount) {
			var op = Mem.getU16(savedOps, 2 * k), sym = op & 255, extra = op >> 8;
			bits(Mem.getI32(clenCodes, 4 * sym), Mem.getU8(clenLens, sym));
			if (sym == 16) bits(extra, 2) else if (sym == 17) bits(extra, 3) else if (sym == 18) bits(extra, 7);
		}
		LibC.free(savedOps);

		// Emit tokens
		for (k in 0...tokCount) {
			var tok = Mem.getI32(toks, 4 * k);
			if (tok < 256) {
				bits(Mem.getI32(litCodes, 4 * tok), Mem.getU8(litLens, tok));
			} else {
				var len = ((tok >> 16) & 255) + 3;
				var d = tok & 32767;
				var le = Mem.getI32(t, LEN_TBL + 4 * len);
				var lSym = le >> 16, lEb = (le >> 8) & 255, lEv = le & 255;
				bits(Mem.getI32(litCodes, 4 * lSym), Mem.getU8(litLens, lSym));
				if (lEb > 0) bits(lEv, lEb);
				var de = d < 512 ? Mem.getI32(t, DIST_SMALL + 4 * d) : Mem.getI32(t, DIST_LARGE + 4 * (d >> 7));
				var dSym = de >> 16, dEb = (de >> 8) & 255;
				var dEv = d < 512 ? de & 255 : d & ((1 << dEb) - 1);
				bits(Mem.getI32(distCodes, 4 * dSym), Mem.getU8(distLens, dSym));
				if (dEb > 0) bits(dEv, dEb);
			}
		}
		// (EOB, then an empty stored block on a byte boundary for sync flush)
		bits(Mem.getI32(litCodes, 4 * 256), Mem.getU8(litLens, 256));
		LibC.free(toks);
		LibC.free(meta);
		bits(0, 3);
		while (count > 0) {
			Mem.setI8(o, 0, acc.toInt());
			o = o.add(1);
			acc = acc >>> 8;
			count -= 8;
		}
		Mem.setI32(o, 0, 0xFFFF0000);
		o = o.add(4);
		var size = o.diff(out).toInt() - 8;
		be(out, 0, size);
		be(out, 4, 0x49444154);
		be(o, 0, crc(t, out.add(4), size + 4));
		return size + 12;
	}
}
