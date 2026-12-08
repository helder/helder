package helder.web.crypto;

import haxe.ds.Vector;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

// Pure-Haxe FIPS 202 (SHA-3, SHAKE) and NIST SP 800-185 (cSHAKE, KMAC) over
// Keccak-f[1600] using 32-bit lane halves (lo, hi) for exact, fast bitwise ops.
class Keccak {
	static final RC_LO:Array<Int> = [
		0x00000001, 0x00008082, 0x0000808a, 0x80008000, 0x0000808b, 0x80000001,
		0x80008081, 0x00008009, 0x0000008a, 0x00000088, 0x80008009, 0x8000000a,
		0x8000808b, 0x0000008b, 0x00008089, 0x00008003, 0x00008002, 0x00000080,
		0x0000800a, 0x8000000a, 0x80008081, 0x00008080, 0x80000001, 0x80008008
	];
	static final RC_HI:Array<Int> = [
		0x00000000, 0x00000000, 0x80000000, 0x80000000, 0x00000000, 0x00000000,
		0x80000000, 0x80000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
		0x00000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000,
		0x00000000, 0x80000000, 0x80000000, 0x80000000, 0x00000000, 0x80000000
	];
	static final ROT:Array<Int> = [
		1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
		27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44
	];
	static final PI:Array<Int> = [
		10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
		15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1
	];

	static function keccakF1600(lo:Vector<Int>, hi:Vector<Int>, rounds = 24):Void {
		var cLo = new Vector<Int>(5);
		var cHi = new Vector<Int>(5);
		var startRound = 24 - rounds;
		for (r in startRound...24) {
			// Theta
			for (x in 0...5) {
				cLo[x] = lo[x] ^ lo[x + 5] ^ lo[x + 10] ^ lo[x + 15] ^ lo[x + 20];
				cHi[x] = hi[x] ^ hi[x + 5] ^ hi[x + 10] ^ hi[x + 15] ^ hi[x + 20];
			}
			for (x in 0...5) {
				var l = (x + 4) % 5;
				var n = (x + 1) % 5;
				// rotl64(C[n], 1)
				var rLo = (cLo[n] << 1) | (cHi[n] >>> 31);
				var rHi = (cHi[n] << 1) | (cLo[n] >>> 31);
				var dLo = cLo[l] ^ rLo;
				var dHi = cHi[l] ^ rHi;
				var y = x;
				while (y < 25) {
					lo[y] ^= dLo;
					hi[y] ^= dHi;
					y += 5;
				}
			}
			// Rho & Pi
			var tLo = lo[1];
			var tHi = hi[1];
			for (i in 0...24) {
				var j = PI[i];
				var s = ROT[i];
				var nextLo = lo[j];
				var nextHi = hi[j];
				if (s < 32) {
					lo[j] = (tLo << s) | (tHi >>> (32 - s));
					hi[j] = (tHi << s) | (tLo >>> (32 - s));
				} else {
					var s2 = s - 32;
					lo[j] = (tHi << s2) | (tLo >>> (32 - s2));
					hi[j] = (tLo << s2) | (tHi >>> (32 - s2));
				}
				tLo = nextLo;
				tHi = nextHi;
			}
			// Chi
			var y = 0;
			while (y < 25) {
				var bLo0 = lo[y];
				var bLo1 = lo[y + 1];
				var bLo2 = lo[y + 2];
				var bLo3 = lo[y + 3];
				var bLo4 = lo[y + 4];
				var bHi0 = hi[y];
				var bHi1 = hi[y + 1];
				var bHi2 = hi[y + 2];
				var bHi3 = hi[y + 3];
				var bHi4 = hi[y + 4];
				lo[y] = bLo0 ^ ((~bLo1) & bLo2);
				lo[y + 1] = bLo1 ^ ((~bLo2) & bLo3);
				lo[y + 2] = bLo2 ^ ((~bLo3) & bLo4);
				lo[y + 3] = bLo3 ^ ((~bLo4) & bLo0);
				lo[y + 4] = bLo4 ^ ((~bLo0) & bLo1);
				hi[y] = bHi0 ^ ((~bHi1) & bHi2);
				hi[y + 1] = bHi1 ^ ((~bHi2) & bHi3);
				hi[y + 2] = bHi2 ^ ((~bHi3) & bHi4);
				hi[y + 3] = bHi3 ^ ((~bHi4) & bHi0);
				hi[y + 4] = bHi4 ^ ((~bHi0) & bHi1);
				y += 5;
			}
			// Iota
			lo[0] ^= RC_LO[r];
			hi[0] ^= RC_HI[r];
		}
	}

	static inline function xorByte(lo:Vector<Int>, hi:Vector<Int>, pos:Int, b:Int):Void {
		var lane = pos >> 3;
		var shift = (pos & 3) << 3;
		if ((pos & 4) == 0) lo[lane] ^= (b & 0xff) << shift
		else hi[lane] ^= (b & 0xff) << shift;
	}

	static inline function getByte(lo:Vector<Int>, hi:Vector<Int>, pos:Int):Int {
		var lane = pos >> 3;
		var shift = (pos & 3) << 3;
		return (((pos & 4) == 0 ? lo[lane] : hi[lane]) >>> shift) & 0xff;
	}

	public static function sponge(rateBytes:Int, padByte:Int, parts:Array<Bytes>, outBytes:Int, rounds = 24):Bytes {
		var lo = new Vector<Int>(25);
		var hi = new Vector<Int>(25);
		for (i in 0...25) {
			lo[i] = 0;
			hi[i] = 0;
		}
		var pos = 0;
		for (part in parts) {
			var len = part.length;
			var i = 0;
			while (i < len) {
				if (pos == 0 && i + rateBytes <= len) {
					var lanes = rateBytes >> 3;
					for (l in 0...lanes) {
						var o = i + (l << 3);
						lo[l] ^= part.get(o) | (part.get(o + 1) << 8) | (part.get(o + 2) << 16) | (part.get(o + 3) << 24);
						hi[l] ^= part.get(o + 4) | (part.get(o + 5) << 8) | (part.get(o + 6) << 16) | (part.get(o + 7) << 24);
					}
					keccakF1600(lo, hi, rounds);
					i += rateBytes;
				} else {
					xorByte(lo, hi, pos++, part.get(i++));
					if (pos == rateBytes) {
						keccakF1600(lo, hi, rounds);
						pos = 0;
					}
				}
			}
		}
		// Pad
		xorByte(lo, hi, pos, padByte);
		xorByte(lo, hi, rateBytes - 1, 0x80);
		keccakF1600(lo, hi, rounds);

		// Squeeze
		var out = Bytes.alloc(outBytes);
		var off = 0;
		while (off < outBytes) {
			var take = outBytes - off < rateBytes ? outBytes - off : rateBytes;
			for (i in 0...take) out.set(off + i, getByte(lo, hi, i));
			off += take;
			if (off < outBytes) keccakF1600(lo, hi, rounds);
		}
		return out;
	}

	// ---- FIPS 202 ----

	public static function sha3_256(data:Bytes):Bytes
		return sponge(136, 0x06, [data], 32);

	public static function sha3_384(data:Bytes):Bytes
		return sponge(104, 0x06, [data], 48);

	public static function sha3_512(data:Bytes):Bytes
		return sponge(72, 0x06, [data], 64);

	public static function shake128(data:Bytes, outBytes:Int):Bytes
		return sponge(168, 0x1f, [data], outBytes);

	public static function shake256(data:Bytes, outBytes:Int):Bytes
		return sponge(136, 0x1f, [data], outBytes);

	// ---- NIST SP 800-185 encoding helpers ----

	static function uintBeBytes(x:Float):Array<Int> {
		if (x == 0) return [0];
		var rev:Array<Int> = [];
		var v = Math.ffloor(x);
		while (v > 0) {
			var b = Std.int(v % 256.0);
			rev.push(b);
			v = Math.ffloor(v / 256.0);
		}
		rev.reverse();
		return rev;
	}

	public static function leftEncode(x:Float):Bytes {
		var bs = uintBeBytes(x);
		var out = Bytes.alloc(1 + bs.length);
		out.set(0, bs.length);
		for (i in 0...bs.length) out.set(1 + i, bs[i]);
		return out;
	}

	public static function rightEncode(x:Float):Bytes {
		var bs = uintBeBytes(x);
		var out = Bytes.alloc(bs.length + 1);
		for (i in 0...bs.length) out.set(i, bs[i]);
		out.set(bs.length, bs.length);
		return out;
	}

	public static function encodeString(s:Bytes):Bytes {
		var le = leftEncode(s.length * 8.0);
		var out = Bytes.alloc(le.length + s.length);
		out.blit(0, le, 0, le.length);
		out.blit(le.length, s, 0, s.length);
		return out;
	}

	public static function bytepad(parts:Array<Bytes>, w:Int):Bytes {
		var buf = new BytesBuffer();
		var lw = leftEncode(w);
		buf.addBytes(lw, 0, lw.length);
		for (p in parts) buf.addBytes(p, 0, p.length);
		var rem = buf.length % w;
		if (rem != 0) {
			var pad = w - rem;
			for (_ in 0...pad) buf.addByte(0);
		}
		return buf.getBytes();
	}

	// ---- cSHAKE128 / cSHAKE256 ----

	public static function cshake(bits:Int, data:Bytes, outBits:Int, ?funcName:Bytes, ?customization:Bytes):Bytes {
		if (outBits < 0 || outBits % 8 != 0) throw CryptoError.operationError("cSHAKE outputLength must be a non-negative multiple of 8");
		var rate = bits == 128 ? 168 : 136;
		var outBytes = outBits >> 3;
		var n = funcName ?? Bytes.alloc(0);
		var s = customization ?? Bytes.alloc(0);
		if (n.length == 0 && s.length == 0) {
			return sponge(rate, 0x1f, [data], outBytes);
		}
		var prefix = bytepad([encodeString(n), encodeString(s)], rate);
		return sponge(rate, 0x04, [prefix, data], outBytes);
	}

	// ---- KMAC128 / KMAC256 ----

	static final KMAC_NAME = Bytes.ofString("KMAC");

	public static function kmac(bits:Int, key:Bytes, data:Bytes, outBits:Int, ?customization:Bytes):Bytes {
		if (outBits < 0 || outBits % 8 != 0) throw CryptoError.operationError("KMAC outputLength must be a non-negative multiple of 8");
		var rate = bits == 128 ? 168 : 136;
		var outBytes = outBits >> 3;
		var s = customization ?? Bytes.alloc(0);
		var prefix = bytepad([encodeString(KMAC_NAME), encodeString(s)], rate);
		var paddedKey = bytepad([encodeString(key)], rate);
		var rightEnc = rightEncode(outBits * 1.0);
		return sponge(rate, 0x04, [prefix, paddedKey, data, rightEnc], outBytes);
	}
}
