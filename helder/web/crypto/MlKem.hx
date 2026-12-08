package helder.web.crypto;

import haxe.ds.Vector;
import haxe.io.Bytes;

@:structInit
private class MlKemParams {
	public final k:Int;
	public final eta1:Int;
	public final eta2:Int;
	public final du:Int;
	public final dv:Int;
	public final ekLen:Int;
	public final ctLen:Int;
}

// Pure-Haxe FIPS 203 ML-KEM (ML-KEM-512, ML-KEM-768, ML-KEM-1024).
class MlKem {
	static inline var N = 256;
	static inline var Q = 3329;
	static inline var INV_128 = 3303; // 128^-1 mod 3329

	static var zetas:Null<Vector<Int>> = null;
	static var gammas:Null<Vector<Int>> = null;

	public static function params(name:String):MlKemParams
		return switch name {
			case "ML-KEM-512": {k: 2, eta1: 3, eta2: 2, du: 10, dv: 4, ekLen: 800, ctLen: 768};
			case "ML-KEM-768": {k: 3, eta1: 2, eta2: 2, du: 10, dv: 4, ekLen: 1184, ctLen: 1088};
			case "ML-KEM-1024": {k: 4, eta1: 2, eta2: 2, du: 11, dv: 5, ekLen: 1568, ctLen: 1568};
			case _: throw CryptoError.notSupported('Unsupported ML-KEM variant: "$name"');
		}

	public static function ekLength(name:String):Int
		return params(name).ekLen;

	public static function ctLength(name:String):Int
		return params(name).ctLen;

	static function bitRev7(x:Int):Int {
		var r = 0;
		for (i in 0...7) if (((x >> i) & 1) != 0) r |= 1 << (6 - i);
		return r;
	}

	static function powMod(base:Int, exp:Int, mod:Int):Int {
		var res = 1;
		var b = base % mod;
		var e = exp;
		while (e > 0) {
			if ((e & 1) != 0) res = (res * b) % mod;
			b = (b * b) % mod;
			e >>= 1;
		}
		return res;
	}

	static function ensureTables():Void {
		if (zetas != null) return;
		var z = new Vector<Int>(128);
		var g = new Vector<Int>(128);
		for (i in 0...128) {
			var br = bitRev7(i);
			z[i] = powMod(17, br, Q);
			g[i] = powMod(17, 2 * br + 1, Q);
		}
		zetas = z;
		gammas = g;
	}

	static inline function modQ(x:Int):Int {
		var r = x % Q;
		return r < 0 ? r + Q : r;
	}

	// ---- Hash / XOF / PRF (FIPS 203 §4.1) ----

	static inline function hashH(data:Bytes):Bytes
		return Keccak.sha3_256(data);

	static inline function hashG(parts:Array<Bytes>):Bytes
		return Keccak.sponge(72, 0x06, parts, 64);

	static inline function hashJ(parts:Array<Bytes>):Bytes
		return Keccak.sponge(136, 0x1f, parts, 32);

	static function prf(eta:Int, s:Bytes, b:Int):Bytes {
		var nb = Bytes.alloc(1);
		nb.set(0, b & 0xff);
		return Keccak.sponge(136, 0x1f, [s, nb], 64 * eta);
	}

	// ---- NTT / InvNTT / MultiplyNTTs (FIPS 203 Algorithms 9-12) ----

	static function ntt(input:Vector<Int>):Vector<Int> {
		ensureTables();
		var z = zetas;
		var f = new Vector<Int>(N);
		for (k in 0...N) f[k] = input[k];
		var i = 1;
		var len = 128;
		while (len >= 2) {
			var start = 0;
			while (start < N) {
				var zeta = z[i++];
				for (j in start...start + len) {
					var t = (zeta * f[j + len]) % Q;
					var a = f[j];
					var b = a - t;
					f[j + len] = b < 0 ? b + Q : b;
					var c = a + t;
					f[j] = c >= Q ? c - Q : c;
				}
				start += len << 1;
			}
			len >>= 1;
		}
		return f;
	}

	static function invNtt(input:Vector<Int>):Vector<Int> {
		ensureTables();
		var z = zetas;
		var f = new Vector<Int>(N);
		for (k in 0...N) f[k] = input[k];
		var i = 127;
		var len = 2;
		while (len <= 128) {
			var start = 0;
			while (start < N) {
				var zeta = z[i--];
				for (j in start...start + len) {
					var t = f[j];
					var s = t + f[j + len];
					f[j] = s >= Q ? s - Q : s;
					var d = f[j + len] - t;
					if (d < 0) d += Q;
					f[j + len] = (zeta * d) % Q;
				}
				start += len << 1;
			}
			len <<= 1;
		}
		for (j in 0...N) f[j] = (f[j] * INV_128) % Q;
		return f;
	}

	static function multiplyNttsAdd(acc:Vector<Int>, a:Vector<Int>, b:Vector<Int>):Void {
		ensureTables();
		var g = gammas;
		for (i in 0...128) {
			var idx = i << 1;
			var a0 = a[idx];
			var a1 = a[idx + 1];
			var b0 = b[idx];
			var b1 = b[idx + 1];
			var t = (a1 * b1) % Q;
			var c0 = (a0 * b0 + t * g[i]) % Q;
			var c1 = (a0 * b1 + a1 * b0) % Q;
			var s0 = acc[idx] + c0;
			acc[idx] = s0 >= Q ? s0 - Q : s0;
			var s1 = acc[idx + 1] + c1;
			acc[idx + 1] = s1 >= Q ? s1 - Q : s1;
		}
	}

	static inline function zeroPoly():Vector<Int> {
		var p = new Vector<Int>(N);
		for (i in 0...N) p[i] = 0;
		return p;
	}

	static function addPoly(a:Vector<Int>, b:Vector<Int>):Vector<Int> {
		var out = new Vector<Int>(N);
		for (i in 0...N) {
			var s = a[i] + b[i];
			out[i] = s >= Q ? s - Q : s;
		}
		return out;
	}

	static function subPoly(a:Vector<Int>, b:Vector<Int>):Vector<Int> {
		var out = new Vector<Int>(N);
		for (i in 0...N) {
			var d = a[i] - b[i];
			out[i] = d < 0 ? d + Q : d;
		}
		return out;
	}

	// ---- Sampling (FIPS 203 Algorithms 7 & 8) ----

	static function sampleNtt(rho:Bytes, b1:Int, b2:Int):Vector<Int> {
		var suffix = Bytes.alloc(2);
		suffix.set(0, b1 & 0xff);
		suffix.set(1, b2 & 0xff);
		var squeezeLen = 840; // 5 SHAKE128 blocks; >99.999999% sufficient on first try
		while (true) {
			var stream = Keccak.sponge(168, 0x1f, [rho, suffix], squeezeLen);
			var a = new Vector<Int>(N);
			var j = 0;
			var pos = 0;
			while (j < N && pos + 3 <= squeezeLen) {
				var c0 = stream.get(pos);
				var c1 = stream.get(pos + 1);
				var c2 = stream.get(pos + 2);
				pos += 3;
				var d1 = c0 | ((c1 & 0x0f) << 8);
				var d2 = (c1 >> 4) | (c2 << 4);
				if (d1 < Q) a[j++] = d1;
				if (d2 < Q && j < N) a[j++] = d2;
			}
			if (j == N) return a;
			squeezeLen <<= 1;
		}
	}

	static function samplePolyCbd(eta:Int, buf:Bytes):Vector<Int> {
		var f = new Vector<Int>(N);
		var bitPos = 0;
		for (i in 0...N) {
			var x = 0;
			for (_ in 0...eta) {
				x += (buf.get(bitPos >> 3) >> (bitPos & 7)) & 1;
				bitPos++;
			}
			var y = 0;
			for (_ in 0...eta) {
				y += (buf.get(bitPos >> 3) >> (bitPos & 7)) & 1;
				bitPos++;
			}
			var d = x - y;
			f[i] = d < 0 ? d + Q : d;
		}
		return f;
	}

	// ---- Compression & Byte Encoding (FIPS 203 §4.2.1, Algorithms 5 & 6) ----

	static inline function compress(x:Int, d:Int):Int
		return Std.int(((x << d) + 1664) / Q) & ((1 << d) - 1);

	static inline function decompress(y:Int, d:Int):Int
		return (y * Q + (1 << (d - 1))) >> d;

	static function byteEncode(f:Vector<Int>, d:Int, out:Bytes, outOff:Int):Void {
		var mask = (1 << d) - 1;
		var acc = 0;
		var bits = 0;
		var pos = outOff;
		for (i in 0...N) {
			acc |= (f[i] & mask) << bits;
			bits += d;
			while (bits >= 8) {
				out.set(pos++, acc & 0xff);
				acc >>>= 8;
				bits -= 8;
			}
		}
	}

	static function byteDecode(buf:Bytes, inOff:Int, d:Int, checkMod:Bool):Vector<Int> {
		var f = new Vector<Int>(N);
		var mask = (1 << d) - 1;
		var acc = 0;
		var bits = 0;
		var pos = inOff;
		for (i in 0...N) {
			while (bits < d) {
				acc |= buf.get(pos++) << bits;
				bits += 8;
			}
			var v = acc & mask;
			acc >>>= d;
			bits -= d;
			if (d == 12) {
				if (checkMod && v >= Q) throw CryptoError.dataError("ML-KEM encapsulation key coefficient out of range");
				if (v >= Q) v -= Q;
			}
			f[i] = v;
		}
		return f;
	}

	static function compressPoly(f:Vector<Int>, d:Int):Vector<Int> {
		var out = new Vector<Int>(N);
		for (i in 0...N) out[i] = compress(f[i], d);
		return out;
	}

	static function decompressPoly(f:Vector<Int>, d:Int):Vector<Int> {
		var out = new Vector<Int>(N);
		for (i in 0...N) out[i] = decompress(f[i], d);
		return out;
	}

	// ---- K-PKE (FIPS 203 Algorithms 13-15) ----

	static function kpkeKeyGen(p:MlKemParams, d:Bytes):{ek:Bytes, dkPke:Bytes} {
		var kb = Bytes.alloc(1);
		kb.set(0, p.k);
		var g = hashG([d, kb]);
		var rho = g.sub(0, 32);
		var sigma = g.sub(32, 32);

		var k = p.k;
		var n = 0;
		var sHat = new Vector<Vector<Int>>(k);
		for (i in 0...k) sHat[i] = ntt(samplePolyCbd(p.eta1, prf(p.eta1, sigma, n++)));
		var eHat = new Vector<Vector<Int>>(k);
		for (i in 0...k) eHat[i] = ntt(samplePolyCbd(p.eta1, prf(p.eta1, sigma, n++)));

		var ek = Bytes.alloc(p.ekLen);
		for (i in 0...k) {
			var tHat = zeroPoly();
			for (j in 0...k) {
				var aij = sampleNtt(rho, j, i);
				multiplyNttsAdd(tHat, aij, sHat[j]);
			}
			tHat = addPoly(tHat, eHat[i]);
			byteEncode(tHat, 12, ek, 384 * i);
		}
		ek.blit(384 * k, rho, 0, 32);

		var dkPke = Bytes.alloc(384 * k);
		for (i in 0...k) byteEncode(sHat[i], 12, dkPke, 384 * i);

		return {ek: ek, dkPke: dkPke};
	}

	static function kpkeEncrypt(p:MlKemParams, ek:Bytes, m:Bytes, r:Bytes):Bytes {
		var k = p.k;
		var tHat = new Vector<Vector<Int>>(k);
		for (i in 0...k) tHat[i] = byteDecode(ek, 384 * i, 12, true);
		var rho = ek.sub(384 * k, 32);

		var n = 0;
		var yHat = new Vector<Vector<Int>>(k);
		for (i in 0...k) yHat[i] = ntt(samplePolyCbd(p.eta1, prf(p.eta1, r, n++)));
		var e1 = new Vector<Vector<Int>>(k);
		for (i in 0...k) e1[i] = samplePolyCbd(p.eta2, prf(p.eta2, r, n++));
		var e2 = samplePolyCbd(p.eta2, prf(p.eta2, r, n++));

		var ct = Bytes.alloc(p.ctLen);
		var uBytesPerPoly = 32 * p.du;
		for (i in 0...k) {
			var uHat = zeroPoly();
			for (j in 0...k) {
				// A^T[i][j] = A[j][i] = SampleNTT(rho || i || j)
				var aji = sampleNtt(rho, i, j);
				multiplyNttsAdd(uHat, aji, yHat[j]);
			}
			var u = addPoly(invNtt(uHat), e1[i]);
			byteEncode(compressPoly(u, p.du), p.du, ct, i * uBytesPerPoly);
		}

		var vHat = zeroPoly();
		for (j in 0...k) multiplyNttsAdd(vHat, tHat[j], yHat[j]);
		var mu = decompressPoly(byteDecode(m, 0, 1, false), 1);
		var v = addPoly(addPoly(invNtt(vHat), e2), mu);
		byteEncode(compressPoly(v, p.dv), p.dv, ct, k * uBytesPerPoly);
		return ct;
	}

	static function kpkeDecrypt(p:MlKemParams, dkPke:Bytes, ct:Bytes):Bytes {
		var k = p.k;
		var uBytesPerPoly = 32 * p.du;
		var prodHat = zeroPoly();
		for (j in 0...k) {
			var u = decompressPoly(byteDecode(ct, j * uBytesPerPoly, p.du, false), p.du);
			var sHat = byteDecode(dkPke, 384 * j, 12, false);
			multiplyNttsAdd(prodHat, sHat, ntt(u));
		}
		var v = decompressPoly(byteDecode(ct, k * uBytesPerPoly, p.dv, false), p.dv);
		var w = subPoly(v, invNtt(prodHat));
		var m = Bytes.alloc(32);
		byteEncode(compressPoly(w, 1), 1, m, 0);
		return m;
	}

	// ---- Public ML-KEM API (FIPS 203 Algorithms 16-21) ----

	public static function validatePublicKey(name:String, ek:Bytes):Void {
		var p = params(name);
		if (ek.length != p.ekLen) throw CryptoError.dataError('Invalid $name public key length: expected ${p.ekLen}');
		for (i in 0...p.k) byteDecode(ek, 384 * i, 12, true);
	}

	public static function publicFromSeed(name:String, seed64:Bytes):Bytes {
		if (seed64.length != 64) throw CryptoError.dataError('Invalid $name private seed length: expected 64');
		var p = params(name);
		return kpkeKeyGen(p, seed64.sub(0, 32)).ek;
	}

	public static function generate(name:String):{publicKey:Bytes, privateKey:Bytes} {
		var seed = Entropy.bytes(64);
		return {publicKey: publicFromSeed(name, seed), privateKey: seed};
	}

	public static function encapsulateInternal(name:String, ek:Bytes, m:Bytes):{ciphertext:Bytes, sharedKey:Bytes} {
		var p = params(name);
		if (ek.length != p.ekLen) throw CryptoError.operationError('Invalid $name public key length');
		if (m.length != 32) throw CryptoError.operationError("ML-KEM encapsulation randomness must be 32 bytes");
		var h = hashH(ek);
		var kr = hashG([m, h]);
		var k = kr.sub(0, 32);
		var r = kr.sub(32, 32);
		var ct = kpkeEncrypt(p, ek, m, r);
		return {ciphertext: ct, sharedKey: k};
	}

	public static function encapsulate(name:String, ek:Bytes):{ciphertext:Bytes, sharedKey:Bytes}
		return encapsulateInternal(name, ek, Entropy.bytes(32));

	public static function decapsulate(name:String, seed64:Bytes, ct:Bytes):Bytes {
		var p = params(name);
		if (seed64.length != 64) throw CryptoError.operationError('Invalid $name private seed length');
		if (ct.length != p.ctLen) throw CryptoError.operationError('Invalid $name ciphertext length: expected ${p.ctLen}');
		var d = seed64.sub(0, 32);
		var z = seed64.sub(32, 32);
		var kp = kpkeKeyGen(p, d);
		var h = hashH(kp.ek);
		var mPrime = kpkeDecrypt(p, kp.dkPke, ct);
		var krPrime = hashG([mPrime, h]);
		var kPrime = krPrime.sub(0, 32);
		var rPrime = krPrime.sub(32, 32);
		var kBar = hashJ([z, ct]);
		var ctPrime = kpkeEncrypt(p, kp.ek, mPrime, rPrime);
		return KeyFormat.constantTimeEquals(ct, ctPrime) ? kPrime : kBar;
	}
}
