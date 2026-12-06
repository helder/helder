import haxe.io.Bytes;
import helder.core.jobs.Spread;
import helder.engine.ui.draw.soft.SoftCanvas;
import hxmc.I64;
import hxmc.unsafe.*;

// A frame as an opaque PNG, its pixels read where they were drawn: bands of
// rows filtered (Up) and deflated at once, each an IDAT chunk of its own
// that ends on a byte (a sync flush), in fixed Huffman codes.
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

	// (the tables: a literal's or a length's bits and their count in the low byte, a distance symbol's base, CRC-32's)
	static inline var LITERALS = 0;
	static inline var LENGTHS = 1024;
	static inline var CRCS = 2560;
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
		var t = LibC.malloc((CRCS + 1024 : I64));
		function reversed(c:Int, n:Int):Int {
			var r = 0;
			for (k in 0...n) r |= ((c >> k) & 1) << (n - 1 - k);
			return r;
		}
		function symbol(v:Int):{bits:Int, n:Int} {
			var n = v < 144 ? 8 : v < 256 ? 9 : v < 280 ? 7 : 8;
			return {bits: reversed(v < 144 ? 0x30 + v : v < 256 ? 0x190 + v - 144 : v < 280 ? v - 256 : 0xC0 + v - 280, n), n: n};
		}
		for (v in 0...256) {
			var s = symbol(v);
			Mem.setI32(t, LITERALS + 4 * v, s.bits << 8 | s.n);
		}
		for (l in 3...259) {
			// (codes of 4 share an extra bit count from 265 on; 258 its own)
			var extra = 0, base = l - 3;
			if (l < 258) while ((base >> extra) >= 8) extra++;
			var s = symbol(l == 258 ? 285 : extra == 0 ? 257 + base : 257 + 4 * extra + (base >> extra));
			var rest = l == 258 ? 0 : base & ((1 << extra) - 1);
			Mem.setI32(t, LENGTHS + 4 * l, (s.bits | rest << s.n) << 8 | (s.n + extra));
		}
		for (i in 0...256) {
			var c = i;
			for (_ in 0...8) c = c & 1 != 0 ? (c >>> 1) ^ 0xEDB88320 : c >>> 1;
			Mem.setI32(t, CRCS + 4 * i, c);
		}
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
		for (i in 0...n) c = Mem.getI32(t.add(CRCS + 4 * ((c ^ Mem.getU8(p.add(i), 0)) & 255)), 0) ^ (c >>> 8);
		return ~c;
	}

	@:hxmc.callback @:hxmc.unsafe static function band(ctx:Ptr, i:Int):Int {
		var src = Mem.getPtr(ctx, PIXELS), t = Mem.getPtr(ctx, TABLES), w = Mem.getI32(ctx, WIDTH), h = Mem.getI32(ctx, HEIGHT), stride = Mem.getI32(ctx, STRIDE);
		var y0 = i * ROWS, y1 = y0 + ROWS < h ? y0 + ROWS : h, n = (3 * w + 1) * (y1 - y0);
		// (a few bytes past the end: matches are compared by words)
		var raw = LibC.malloc((n + 16 : I64)), o = raw, a = 1, b = 0;
		Mem.setI64(raw, n, 0);
		Mem.setI64(raw, n + 8, 0);
		for (y in y0...y1) {
			var p = src.add(stride * y);
			Mem.setI8(o, 0, y == 0 ? 0 : 2);
			o = o.add(1);
			if (y == 0) for (_ in 0...w) {
				Mem.setI8(o, 0, Mem.getU8(p, 0));
				Mem.setI8(o, 1, Mem.getU8(p, 1));
				Mem.setI8(o, 2, Mem.getU8(p, 2));
				o = o.add(3);
				p = p.add(4);
			} else {
				var up = p.add(-stride);
				for (_ in 0...w) {
					var v = Mem.getI32(p, 0), u = Mem.getI32(up, 0);
					// (each byte less the one above, no borrow between them)
					var d = ((v | 0x80808080) - (u & 0x7F7F7F7F)) ^ ((v ^ ~u) & 0x80808080);
					Mem.setI16(o, 0, d);
					Mem.setI8(o, 2, d >> 16);
					o = o.add(3);
					p = p.add(4);
					up = up.add(4);
				}
			}
		}
		// (sums of 5552 bytes fit an unsigned Int: half as many here)
		var k = 0;
		while (k < n) {
			var e = k + 2776 < n ? k + 2776 : n;
			while (k < e) {
				a += Mem.getU8(raw.add(k), 0);
				b += a;
				k++;
			}
			a %= MOD;
			b %= MOD;
		}
		var out = LibC.malloc((n + (n >> 3) + 64 : I64)), size = deflate(raw, n, out, i == 0, t);
		LibC.free(raw);
		var r = ctx.add(BANDS + BAND * i);
		Mem.setPtr(r, 0, out);
		Mem.setI32(r, 8, size);
		Mem.setI32(r, 12, n);
		Mem.setI32(r, 16, a);
		Mem.setI32(r, 20, b);
		return 0;
	}

	// the chunk of raw's n bytes written at out, its length
	@:hxmc.unsafe static function deflate(raw:Ptr, n:Int, out:Ptr, first:Bool, t:Ptr):Int {
		var heads = LibC.malloc((16384 : I64));
		LibC.memset(heads, 255, 16384);
		var o = out.add(8), acc:I64 = 0, count = 0, i = 0;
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
		// (not the last block, fixed codes)
		bits(2, 3);
		while (i < n) {
			var at = raw.add(i), v = Mem.getI32(at, 0), len = 0, from = 0;
			if (i + 4 <= n) {
				var head = heads.add(4 * ((v * -1640531535) >>> 20));
				from = Mem.getI32(head, 0);
				Mem.setI32(head, 0, i);
				if (from >= 0 && i - from <= 32768 && Mem.getI32(raw.add(from), 0) == v) {
					var max = n - i < 258 ? n - i : 258, q = raw.add(from);
					len = 4;
					while (len + 8 <= max && Mem.getI64(at.add(len), 0) == Mem.getI64(q.add(len), 0)) len += 8;
					while (len < max && Mem.getU8(at.add(len), 0) == Mem.getU8(q.add(len), 0)) len++;
				}
			}
			if (len == 0) {
				var s = Mem.getI32(t.add(LITERALS + 4 * (v & 255)), 0);
				bits(s >> 8, s & 255);
				i++;
				continue;
			}
			var s = Mem.getI32(t.add(LENGTHS + 4 * len), 0), d = i - from - 1, extra = 0;
			bits(s >> 8, s & 255);
			while ((d >> extra) >= 4) extra++;
			// (five bits, the most significant first)
			var c = d < 4 ? d : 2 * extra + (d >> extra);
			bits((c & 1) << 4 | (c & 2) << 2 | (c & 4) | (c & 8) >> 2 | c >> 4 | (d & ((1 << extra) - 1)) << 5, 5 + extra);
			i += len;
		}
		LibC.free(heads);
		// (the block's end, an empty stored one on a byte)
		bits(0, 7);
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
