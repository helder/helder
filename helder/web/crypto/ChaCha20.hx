package helder.web.crypto;

import haxe.ds.Vector;
import haxe.io.Bytes;

// Pure-Haxe RFC 8439 ChaCha20-Poly1305 AEAD.
// Poly1305 uses 10 limbs of 13 bits in Float (10 * 13 = 130 bits exactly,
// max product term ~4e9 << 2^53) for exact, overflow-free arithmetic mod 2^130 - 5.
class ChaCha20 {
	static inline function rotl32(v:Int, n:Int):Int
		return (v << n) | (v >>> (32 - n));

	static inline function getLe32(b:Bytes, off:Int):Int
		return b.get(off) | (b.get(off + 1) << 8) | (b.get(off + 2) << 16) | (b.get(off + 3) << 24);

	static inline function putLe32(b:Bytes, off:Int, v:Int):Void {
		b.set(off, v & 0xff);
		b.set(off + 1, (v >>> 8) & 0xff);
		b.set(off + 2, (v >>> 16) & 0xff);
		b.set(off + 3, (v >>> 24) & 0xff);
	}

	static inline function qr(s:Vector<Int>, a:Int, b:Int, c:Int, d:Int):Void {
		s[a] = (s[a] + s[b]) | 0;
		s[d] = rotl32(s[d] ^ s[a], 16);
		s[c] = (s[c] + s[d]) | 0;
		s[b] = rotl32(s[b] ^ s[c], 12);
		s[a] = (s[a] + s[b]) | 0;
		s[d] = rotl32(s[d] ^ s[a], 8);
		s[c] = (s[c] + s[d]) | 0;
		s[b] = rotl32(s[b] ^ s[c], 7);
	}

	static function chacha20Block(key:Bytes, counter:Int, nonce:Bytes, out:Bytes):Void {
		var init = new Vector<Int>(16);
		init[0] = 0x61707865;
		init[1] = 0x3320646e;
		init[2] = 0x79622d32;
		init[3] = 0x6b206574;
		for (i in 0...8) init[4 + i] = getLe32(key, i << 2);
		init[12] = counter;
		init[13] = getLe32(nonce, 0);
		init[14] = getLe32(nonce, 4);
		init[15] = getLe32(nonce, 8);

		var st = new Vector<Int>(16);
		for (i in 0...16) st[i] = init[i];
		for (_ in 0...10) {
			qr(st, 0, 4, 8, 12);
			qr(st, 1, 5, 9, 13);
			qr(st, 2, 6, 10, 14);
			qr(st, 3, 7, 11, 15);
			qr(st, 0, 5, 10, 15);
			qr(st, 1, 6, 11, 12);
			qr(st, 2, 7, 8, 13);
			qr(st, 3, 4, 9, 14);
		}
		for (i in 0...16) putLe32(out, i << 2, (st[i] + init[i]) | 0);
	}

	static function chacha20Xor(key:Bytes, counter:Int, nonce:Bytes, data:Bytes, dataOff:Int, dataLen:Int):Bytes {
		var out = Bytes.alloc(dataLen);
		var block = Bytes.alloc(64);
		var pos = 0;
		var ctr = counter;
		while (pos < dataLen) {
			chacha20Block(key, ctr++, nonce, block);
			var take = dataLen - pos < 64 ? dataLen - pos : 64;
			for (i in 0...take) out.set(pos + i, data.get(dataOff + pos + i) ^ block.get(i));
			pos += take;
		}
		return out;
	}

	// ---- Poly1305 (10 x 13-bit limbs mod 2^130 - 5) ----

	static function unpack13(b:Bytes, len:Int, hiBit:Int):Array<Float> {
		var limbs:Array<Float> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		var acc = 0;
		var bits = 0;
		var idx = 0;
		for (i in 0...len) {
			acc |= b.get(i) << bits;
			bits += 8;
			while (bits >= 13 && idx < 10) {
				limbs[idx++] = acc & 0x1fff;
				acc >>>= 13;
				bits -= 13;
			}
		}
		if (hiBit != 0) {
			acc |= 1 << bits;
			bits += 1;
		}
		while (bits > 0 && idx < 10) {
			limbs[idx++] = acc & 0x1fff;
			acc >>>= 13;
			bits -= 13;
		}
		return limbs;
	}

	static function polyCarry(h:Array<Float>):Void {
		for (i in 0...10) {
			var c = Math.ffloor(h[i] / 8192.0);
			h[i] -= c * 8192.0;
			if (i < 9) h[i + 1] += c
			else h[0] += 5.0 * c;
		}
	}

	static function poly1305(otk:Bytes, macData:Bytes):Bytes {
		var rBytes = otk.sub(0, 16);
		rBytes.set(3, rBytes.get(3) & 15);
		rBytes.set(7, rBytes.get(7) & 15);
		rBytes.set(11, rBytes.get(11) & 15);
		rBytes.set(15, rBytes.get(15) & 15);
		rBytes.set(4, rBytes.get(4) & 252);
		rBytes.set(8, rBytes.get(8) & 252);
		rBytes.set(12, rBytes.get(12) & 252);
		var r = unpack13(rBytes, 16, 0);

		var h:Array<Float> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		var blk = Bytes.alloc(16);
		var pos = 0;
		while (pos < macData.length) {
			var take = macData.length - pos < 16 ? macData.length - pos : 16;
			blk.blit(0, macData, pos, take);
			pos += take;
			var m = unpack13(blk, take, 1);
			for (i in 0...10) h[i] += m[i];
			// h = (h * r) mod (2^130 - 5)
			var t:Array<Float> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
			for (i in 0...10) {
				var hi = h[i];
				for (j in 0...10) t[i + j] += hi * r[j];
			}
			for (i in 0...10) h[i] = t[i] + 5.0 * t[i + 10];
			polyCarry(h);
			polyCarry(h);
		}
		// Final canonical reduction mod 2^130 - 5
		polyCarry(h);
		polyCarry(h);
		var g:Array<Float> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		var borrow = 0;
		for (i in 0...10) {
			var sub = (i == 0 ? 8187 : 8191) + borrow;
			var diff = Std.int(h[i]) - sub;
			if (diff < 0) {
				g[i] = diff + 8192;
				borrow = 1;
			} else {
				g[i] = diff;
				borrow = 0;
			}
		}
		if (borrow == 0) {
			for (i in 0...10) h[i] = g[i];
		}

		// Pack 128 low bits of h to little-endian bytes and add s (otk[16..31]) mod 2^128
		var out = Bytes.alloc(16);
		var acc = 0;
		var bits = 0;
		var outIdx = 0;
		for (i in 0...10) {
			acc |= Std.int(h[i]) << bits;
			bits += 13;
			while (bits >= 8 && outIdx < 16) {
				out.set(outIdx++, acc & 0xff);
				acc >>>= 8;
				bits -= 8;
			}
		}
		var carry = 0;
		for (i in 0...16) {
			var sum = out.get(i) + otk.get(16 + i) + carry;
			out.set(i, sum & 0xff);
			carry = sum >> 8;
		}
		return out;
	}

	static function buildMacData(aad:Bytes, ct:Bytes, ctOff:Int, ctLen:Int):Bytes {
		var aadPad = (16 - (aad.length & 15)) & 15;
		var ctPad = (16 - (ctLen & 15)) & 15;
		var total = aad.length + aadPad + ctLen + ctPad + 16;
		var out = Bytes.alloc(total);
		var pos = 0;
		if (aad.length > 0) out.blit(pos, aad, 0, aad.length);
		pos += aad.length + aadPad;
		if (ctLen > 0) out.blit(pos, ct, ctOff, ctLen);
		pos += ctLen + ctPad;
		putLe32(out, pos, aad.length);
		putLe32(out, pos + 4, 0);
		putLe32(out, pos + 8, ctLen);
		putLe32(out, pos + 12, 0);
		return out;
	}

	public static function encrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, data:Bytes):Bytes {
		if (key.length != 32) throw CryptoError.operationError("ChaCha20-Poly1305 requires a 256-bit key");
		if (iv.length != 12) throw CryptoError.operationError("ChaCha20-Poly1305 iv must be 12 bytes");
		var otkBlock = Bytes.alloc(64);
		chacha20Block(key, 0, iv, otkBlock);
		var otk = otkBlock.sub(0, 32);
		var ct = chacha20Xor(key, 1, iv, data, 0, data.length);
		var macData = buildMacData(aad ?? Bytes.alloc(0), ct, 0, ct.length);
		var tag = poly1305(otk, macData);
		var out = Bytes.alloc(ct.length + 16);
		if (ct.length > 0) out.blit(0, ct, 0, ct.length);
		out.blit(ct.length, tag, 0, 16);
		return out;
	}

	public static function decrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, data:Bytes):Bytes {
		if (key.length != 32) throw CryptoError.operationError("ChaCha20-Poly1305 requires a 256-bit key");
		if (iv.length != 12) throw CryptoError.operationError("ChaCha20-Poly1305 iv must be 12 bytes");
		if (data.length < 16) throw CryptoError.operationError("ChaCha20-Poly1305 ciphertext shorter than 16-byte tag");
		var cLen = data.length - 16;
		var otkBlock = Bytes.alloc(64);
		chacha20Block(key, 0, iv, otkBlock);
		var otk = otkBlock.sub(0, 32);
		var macData = buildMacData(aad ?? Bytes.alloc(0), data, 0, cLen);
		var expectedTag = poly1305(otk, macData);
		if (!KeyFormat.constantTimeEquals(expectedTag, data.sub(cLen, 16)))
			throw CryptoError.operationError("ChaCha20-Poly1305 authentication tag mismatch");
		return chacha20Xor(key, 1, iv, data, 0, cLen);
	}
}
