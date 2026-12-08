package helder.web.crypto;

import haxe.ds.Vector;
import haxe.io.Bytes;

private typedef Fe = Array<Float>;

@:structInit
private class Point {
	public var x:Fe;
	public var y:Fe;
	public var z:Fe;
	public var t:Fe;
}

// Pure-Haxe RFC 7748 (X25519) and RFC 8032 (Ed25519) over GF(2^255 - 19).
// Field elements use 16 limbs of 16 bits in IEEE-754 Float (exact up to 2^53),
// giving fast, overflow-free, platform-independent arithmetic across all targets.
class Curve25519 {
	// Curve constants (big-endian hex)
	// d = -121665/121666 mod p
	static final D_HEX = "52036cee2b6ffe738cc740797779e89800700a4d4141d8ab75eb4dca135978a3";
	// sqrt(-1) = 2^((p-1)/4) mod p
	static final I_HEX = "2b8324804fc1df0b2b4d00993dfbd7a72f431806ad2fe478c4ee1b274a0ea0b0";
	// Base point B
	static final BX_HEX = "216936d3cd6e53fec0a4e231fdd6dc5c692cc7609525a7b2c9562d608f25d51a";
	static final BY_HEX = "6666666666666666666666666666666666666666666666666666666666666658";
	// Group order L = 2^252 + 27742317777372353535851937790883648493 (big-endian hex)
	static final L_HEX = "1000000000000000000000000000000014def9dea2f79cd65812631a5cf5d3ed";

	static var cachedD:Null<Fe> = null;
	static var cachedD2:Null<Fe> = null;
	static var cachedI:Null<Fe> = null;
	static var cachedB:Null<Point> = null;
	static var cachedL:Null<Vector<Int>> = null;

	// ---- GF(2^255 - 19) field arithmetic ----

	static inline function feZero():Fe
		return [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];

	static inline function feOne():Fe
		return [1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];

	static function feCopy(a:Fe):Fe {
		var o = feZero();
		for (i in 0...16) o[i] = a[i];
		return o;
	}

	static function feFromBeHex(hex:String):Fe {
		var be = Bytes.ofHex(hex);
		var le = Bytes.alloc(32);
		for (i in 0...32) le.set(i, be.get(31 - i));
		return feUnpack(le);
	}

	static function feUnpack(b:Bytes):Fe {
		var o = feZero();
		for (i in 0...16) o[i] = b.get(2 * i) + 256.0 * b.get(2 * i + 1);
		o[15] = Std.int(o[15]) & 0x7fff;
		return o;
	}

	static function car(o:Fe):Void {
		for (i in 0...16) {
			o[i] += 65536.0;
			var c = Math.ffloor(o[i] / 65536.0);
			o[i] -= c * 65536.0;
			if (i < 15) o[i + 1] += c - 1.0
			else o[0] += 38.0 * (c - 1.0);
		}
	}

	static function fePack(n:Fe):Bytes {
		var t = feCopy(n);
		car(t);
		car(t);
		car(t);
		var m = feZero();
		for (_ in 0...2) {
			m[0] = t[0] - 0xffed;
			for (i in 1...15) {
				m[i] = t[i] - 0xffff - ((Std.int(m[i - 1]) >> 16) & 1);
				m[i - 1] = Std.int(m[i - 1]) & 0xffff;
			}
			m[15] = t[15] - 0x7fff - ((Std.int(m[14]) >> 16) & 1);
			var borrow = (Std.int(m[15]) >> 16) & 1;
			m[14] = Std.int(m[14]) & 0xffff;
			if (borrow == 0) {
				for (i in 0...16) t[i] = m[i];
			}
		}
		var out = Bytes.alloc(32);
		for (i in 0...16) {
			var v = Std.int(t[i]);
			out.set(2 * i, v & 0xff);
			out.set(2 * i + 1, (v >> 8) & 0xff);
		}
		return out;
	}

	static function feAdd(a:Fe, b:Fe):Fe {
		var o = feZero();
		for (i in 0...16) o[i] = a[i] + b[i];
		return o;
	}

	static function feSub(a:Fe, b:Fe):Fe {
		var o = feZero();
		for (i in 0...16) o[i] = a[i] - b[i];
		return o;
	}

	static function feNeg(a:Fe):Fe {
		var o = feZero();
		for (i in 0...16) o[i] = -a[i];
		return o;
	}

	static function feMul(a:Fe, b:Fe):Fe {
		var t:Array<Float> = [
			0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
		];
		for (i in 0...16) {
			var ai = a[i];
			for (j in 0...16) t[i + j] += ai * b[j];
		}
		var o = feZero();
		for (i in 0...15) o[i] = t[i] + 38.0 * t[i + 16];
		o[15] = t[15];
		car(o);
		car(o);
		return o;
	}

	static inline function feSq(a:Fe):Fe
		return feMul(a, a);

	static function feMulSmall(a:Fe, s:Float):Fe {
		var o = feZero();
		for (i in 0...16) o[i] = a[i] * s;
		car(o);
		car(o);
		return o;
	}

	// a^(p - 2) = a^(2^255 - 21)
	static function feInv(a:Fe):Fe {
		var c = feCopy(a);
		var i = 253;
		while (i >= 0) {
			c = feSq(c);
			if (i != 2 && i != 4) c = feMul(c, a);
			i--;
		}
		return c;
	}

	// a^((p - 5) / 8) = a^(2^252 - 3)
	static function fePow2523(a:Fe):Fe {
		var c = feCopy(a);
		var i = 250;
		while (i >= 0) {
			c = feSq(c);
			if (i != 1) c = feMul(c, a);
			i--;
		}
		return c;
	}

	static function feIsZero(a:Fe):Bool {
		var b = fePack(a);
		var acc = 0;
		for (i in 0...32) acc |= b.get(i);
		return acc == 0;
	}

	static function feEquals(a:Fe, b:Fe):Bool
		return feIsZero(feSub(a, b));

	static function getD():Fe {
		if (cachedD == null) cachedD = feFromBeHex(D_HEX);
		return cachedD;
	}

	static function getD2():Fe {
		if (cachedD2 == null) {
			var d = getD();
			cachedD2 = feAdd(d, d);
			car(cachedD2);
			car(cachedD2);
		}
		return cachedD2;
	}

	static function getI():Fe {
		if (cachedI == null) cachedI = feFromBeHex(I_HEX);
		return cachedI;
	}

	static function getBasePoint():Point {
		if (cachedB == null) {
			var bx = feFromBeHex(BX_HEX);
			var by = feFromBeHex(BY_HEX);
			cachedB = {x: bx, y: by, z: feOne(), t: feMul(bx, by)};
		}
		return cachedB;
	}

	static function getL():Vector<Int> {
		if (cachedL == null) cachedL = Rsa.fromBytes(Bytes.ofHex(L_HEX));
		return cachedL;
	}

	// ---- X25519 (RFC 7748) ----

	static function cswap(swap:Int, a:Fe, b:Fe):Void {
		if (swap == 0) return;
		for (i in 0...16) {
			var tmp = a[i];
			a[i] = b[i];
			b[i] = tmp;
		}
	}

	public static function x25519ScalarMult(scalar:Bytes, uCoord:Bytes):Bytes {
		if (scalar.length != 32 || uCoord.length != 32) throw CryptoError.dataError("Invalid X25519 key length");
		var k = Bytes.alloc(32);
		k.blit(0, scalar, 0, 32);
		k.set(0, k.get(0) & 248);
		k.set(31, (k.get(31) & 127) | 64);

		var x1 = feUnpack(uCoord);
		var x2 = feOne();
		var z2 = feZero();
		var x3 = feCopy(x1);
		var z3 = feOne();
		var swap = 0;

		var pos = 254;
		while (pos >= 0) {
			var kt = (k.get(pos >> 3) >> (pos & 7)) & 1;
			swap ^= kt;
			cswap(swap, x2, x3);
			cswap(swap, z2, z3);
			swap = kt;

			var a = feAdd(x2, z2);
			var aa = feSq(a);
			var b = feSub(x2, z2);
			var bb = feSq(b);
			var e = feSub(aa, bb);
			var c = feAdd(x3, z3);
			var d = feSub(x3, z3);
			var da = feMul(d, a);
			var cb = feMul(c, b);
			x3 = feSq(feAdd(da, cb));
			z3 = feMul(x1, feSq(feSub(da, cb)));
			x2 = feMul(aa, bb);
			z2 = feMul(e, feAdd(aa, feMulSmall(e, 121665.0)));
			pos--;
		}
		cswap(swap, x2, x3);
		cswap(swap, z2, z3);
		return fePack(feMul(x2, feInv(z2)));
	}

	public static function x25519PublicFromPrivate(privateRaw:Bytes):Bytes {
		var base = Bytes.alloc(32);
		base.set(0, 9);
		return x25519ScalarMult(privateRaw, base);
	}

	public static function x25519Generate():CryptoBackend.RawKeyPair {
		var priv = Entropy.bytes(32);
		var pub = x25519PublicFromPrivate(priv);
		return {publicKey: pub, privateKey: priv};
	}

	public static function x25519Derive(privateRaw:Bytes, publicRaw:Bytes):Bytes {
		var secret = x25519ScalarMult(privateRaw, publicRaw);
		var acc = 0;
		for (i in 0...32) acc |= secret.get(i);
		if (acc == 0) throw CryptoError.operationError("X25519 derived shared secret is all zeros");
		return secret;
	}

	// ---- Ed25519 (RFC 8032) ----

	static inline function pointIdentity():Point
		return {x: feZero(), y: feOne(), z: feOne(), t: feZero()};

	// Complete unified addition on twisted Edwards curve (-x^2 + y^2 = 1 + d x^2 y^2)
	static function pointAdd(p:Point, q:Point):Point {
		var a = feMul(feSub(p.y, p.x), feSub(q.y, q.x));
		var b = feMul(feAdd(p.y, p.x), feAdd(q.y, q.x));
		var c = feMul(feMul(p.t, getD2()), q.t);
		var d = feMul(p.z, q.z);
		d = feAdd(d, d);
		var e = feSub(b, a);
		var f = feSub(d, c);
		var g = feAdd(d, c);
		var h = feAdd(b, a);
		return {
			x: feMul(e, f),
			y: feMul(g, h),
			z: feMul(f, g),
			t: feMul(e, h)
		};
	}

	static function pointScalarMult(p:Point, scalarLe:Bytes):Point {
		var r = pointIdentity();
		var q = p;
		for (byteIdx in 0...scalarLe.length) {
			var byte = scalarLe.get(byteIdx);
			for (bit in 0...8) {
				if ((byte >> bit) & 1 != 0) r = pointAdd(r, q);
				q = pointAdd(q, q);
			}
		}
		return r;
	}

	static function pointEncode(p:Point):Bytes {
		var zInv = feInv(p.z);
		var x = feMul(p.x, zInv);
		var y = feMul(p.y, zInv);
		var out = fePack(y);
		var xBytes = fePack(x);
		out.set(31, (out.get(31) & 0x7f) | ((xBytes.get(0) & 1) << 7));
		return out;
	}

	static function pointDecode(b:Bytes):Null<Point> {
		if (b.length != 32) return null;
		var sign = (b.get(31) >> 7) & 1;
		// Check canonical y < p (p = 2^255 - 19 = [0xed, 0xff, ..., 0xff, 0x7f])
		var top = b.get(31) & 0x7f;
		if (top == 0x7f) {
			var allFF = true;
			for (i in 1...31) if (b.get(i) != 0xff) {
				allFF = false;
				break;
			}
			if (allFF && b.get(0) >= 0xed) return null;
		}
		var y = feUnpack(b);
		var y2 = feSq(y);
		var u = feSub(y2, feOne());
		var v = feAdd(feMul(getD(), y2), feOne());
		var v2 = feSq(v);
		var v3 = feMul(v2, v);
		var v4 = feSq(v2);
		var v7 = feMul(v4, v3);
		var x = feMul(feMul(u, v3), fePow2523(feMul(u, v7)));
		var check = feMul(v, feSq(x));
		if (!feEquals(check, u)) {
			x = feMul(x, getI());
			if (!feEquals(feMul(v, feSq(x)), u)) return null;
		}
		var xPacked = fePack(x);
		var xZero = true;
		for (i in 0...32) if (xPacked.get(i) != 0) {
			xZero = false;
			break;
		}
		if (xZero && sign == 1) return null;
		if ((xPacked.get(0) & 1) != sign) x = feNeg(x);
		return {x: x, y: y, z: feOne(), t: feMul(x, y)};
	}

	static function pointIsSmallOrder(p:Point):Bool {
		var q = pointAdd(p, p);
		q = pointAdd(q, q);
		q = pointAdd(q, q);
		return feIsZero(q.x) && feEquals(q.y, q.z);
	}

	static function pointEquals(p:Point, q:Point):Bool
		return feEquals(feMul(p.x, q.z), feMul(q.x, p.z)) && feEquals(feMul(p.y, q.z), feMul(q.y, p.z));

	static function reverseBytes(b:Bytes):Bytes {
		var out = Bytes.alloc(b.length);
		for (i in 0...b.length) out.set(i, b.get(b.length - 1 - i));
		return out;
	}

	static function scalarFromLe(b:Bytes):Vector<Int>
		return Rsa.fromBytes(reverseBytes(b));

	static function scalarToLe32(v:Vector<Int>):Bytes
		return reverseBytes(Rsa.toBytes(v, 32));

	static function reduceModL(leBytes:Bytes):Vector<Int>
		return Rsa.mod(scalarFromLe(leBytes), getL());

	static function concatBytes(parts:Array<Bytes>):Bytes {
		var total = 0;
		for (p in parts) total += p.length;
		var out = Bytes.alloc(total);
		var pos = 0;
		for (p in parts) {
			out.blit(pos, p, 0, p.length);
			pos += p.length;
		}
		return out;
	}

	public static function ed25519PublicFromPrivate(sha512:Bytes->Bytes, seed:Bytes):Bytes {
		if (seed.length != 32) throw CryptoError.dataError("Invalid Ed25519 private key length");
		var h = sha512(seed);
		var a = h.sub(0, 32);
		a.set(0, a.get(0) & 248);
		a.set(31, (a.get(31) & 63) | 64);
		return pointEncode(pointScalarMult(getBasePoint(), a));
	}

	public static function ed25519Generate(sha512:Bytes->Bytes):CryptoBackend.RawKeyPair {
		var seed = Entropy.bytes(32);
		var pub = ed25519PublicFromPrivate(sha512, seed);
		return {publicKey: pub, privateKey: seed};
	}

	public static function ed25519Sign(sha512:Bytes->Bytes, seed:Bytes, data:Bytes):Bytes {
		if (seed.length != 32) throw CryptoError.dataError("Invalid Ed25519 private key length");
		var h = sha512(seed);
		var aBytes = h.sub(0, 32);
		aBytes.set(0, aBytes.get(0) & 248);
		aBytes.set(31, (aBytes.get(31) & 63) | 64);
		var prefix = h.sub(32, 32);
		var pubBytes = pointEncode(pointScalarMult(getBasePoint(), aBytes));

		var rScalar = reduceModL(sha512(concatBytes([prefix, data])));
		var rLe = scalarToLe32(rScalar);
		var rPointBytes = pointEncode(pointScalarMult(getBasePoint(), rLe));

		var kScalar = reduceModL(sha512(concatBytes([rPointBytes, pubBytes, data])));
		var aScalar = scalarFromLe(aBytes);
		var l = getL();
		var sScalar = Rsa.mod(Rsa.add(rScalar, Rsa.mul(kScalar, aScalar)), l);
		var sLe = scalarToLe32(sScalar);

		var sig = Bytes.alloc(64);
		sig.blit(0, rPointBytes, 0, 32);
		sig.blit(32, sLe, 0, 32);
		return sig;
	}

	public static function ed25519Verify(sha512:Bytes->Bytes, pubBytes:Bytes, signature:Bytes, data:Bytes):Bool {
		if (pubBytes.length != 32 || signature.length != 64) return false;
		var aPoint = pointDecode(pubBytes);
		if (aPoint == null || pointIsSmallOrder(aPoint)) return false;

		var rBytes = signature.sub(0, 32);
		var sBytes = signature.sub(32, 32);
		var rPoint = pointDecode(rBytes);
		if (rPoint == null || pointIsSmallOrder(rPoint)) return false;

		var sScalar = scalarFromLe(sBytes);
		if (Rsa.cmp(sScalar, getL()) >= 0) return false;

		var kScalar = reduceModL(sha512(concatBytes([rBytes, pubBytes, data])));
		var kLe = scalarToLe32(kScalar);

		// Cofactorless verification: S * B == R + k * A
		var lhs = pointScalarMult(getBasePoint(), sBytes);
		var rhs = pointAdd(rPoint, pointScalarMult(aPoint, kLe));
		return pointEquals(lhs, rhs);
	}
}
