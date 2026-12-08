package helder.web.crypto;

import haxe.ds.Vector;
import haxe.io.Bytes;

private typedef Fe448 = Array<Float>;

@:structInit
private class Point448 {
	public var x:Fe448;
	public var y:Fe448;
	public var z:Fe448;
}

// Pure-Haxe RFC 7748 (X448) and RFC 8032 (Ed448) over GF(2^448 - 2^224 - 1).
// Field elements use 28 limbs of 16 bits in IEEE-754 Float (exact up to 2^53),
// exploiting the Goldilocks Solinas prime identity phi^2 = phi + 1 (phi = 2^224).
class Curve448 {
	// Base point B (big-endian hex, RFC 8032 §5.2)
	static final BX_HEX = "4f1970c66bed0ded221d15a622bf36da9e146570470f1767ea6de324a3d3a46412ae1af72ab66511433b80e18b00938e2626a82bc70cc05e";
	static final BY_HEX = "693f46716eb6bc248876203756c9c7624bea73736ca3984087789c1e05a0c2d73ad3ff1ce67c39c4fdbd132c4ed7c8ad9808795bf230fa14";
	// Group order L = 2^446 - 13818066809895115352007386748515426880336692474882178609894547503885
	static final L_HEX = "3fffffffffffffffffffffffffffffffffffffffffffffffffffffff7cca23e9c44edb49aed63690216cc2728dc58f552378c292ab5844f3";
	// d = -39081 mod p = p - 39081
	static final D_HEX = "fffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffffffffffffffffffffffffffffffffffffffffffffffff6756";

	static var cachedD:Null<Fe448> = null;
	static var cachedB:Null<Point448> = null;
	static var cachedL:Null<Vector<Int>> = null;

	// ---- GF(2^448 - 2^224 - 1) field arithmetic ----

	static inline function feZero():Fe448
		return [
			0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
			0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
		];

	static inline function feOne():Fe448
		return [
			1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
			0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
		];

	static function feCopy(a:Fe448):Fe448 {
		var o = feZero();
		for (i in 0...28) o[i] = a[i];
		return o;
	}

	static function feFromBeHex(hex:String):Fe448 {
		var be = Bytes.ofHex(hex);
		var le = Bytes.alloc(56);
		for (i in 0...56) le.set(i, be.get(55 - i));
		return feUnpack(le);
	}

	static function feUnpack(b:Bytes):Fe448 {
		var o = feZero();
		for (i in 0...28) o[i] = b.get(2 * i) + 256.0 * b.get(2 * i + 1);
		return o;
	}

	static function car(o:Fe448):Void {
		for (i in 0...28) {
			o[i] += 65536.0;
			var c = Math.ffloor(o[i] / 65536.0);
			o[i] -= c * 65536.0;
			var carry = c - 1.0;
			if (i < 27) {
				o[i + 1] += carry;
			} else {
				o[0] += carry;
				o[14] += carry;
			}
		}
	}

	static function fePack(n:Fe448):Bytes {
		var t = feCopy(n);
		car(t);
		car(t);
		car(t);
		var m = feZero();
		for (_ in 0...2) {
			var borrow = 0;
			for (i in 0...28) {
				var pi = i == 14 ? 0xfffe : 0xffff;
				var diff = Std.int(t[i]) - pi - borrow;
				if (diff < 0) {
					m[i] = diff + 65536;
					borrow = 1;
				} else {
					m[i] = diff;
					borrow = 0;
				}
			}
			if (borrow == 0) {
				for (i in 0...28) t[i] = m[i];
			}
		}
		var out = Bytes.alloc(56);
		for (i in 0...28) {
			var v = Std.int(t[i]);
			out.set(2 * i, v & 0xff);
			out.set(2 * i + 1, (v >> 8) & 0xff);
		}
		return out;
	}

	static function feAdd(a:Fe448, b:Fe448):Fe448 {
		var o = feZero();
		for (i in 0...28) o[i] = a[i] + b[i];
		return o;
	}

	static function feSub(a:Fe448, b:Fe448):Fe448 {
		var o = feZero();
		for (i in 0...28) o[i] = a[i] - b[i];
		return o;
	}

	static function feNeg(a:Fe448):Fe448 {
		var o = feZero();
		for (i in 0...28) o[i] = -a[i];
		return o;
	}

	static function feMul(a:Fe448, b:Fe448):Fe448 {
		var t:Array<Float> = [
			0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
		];
		for (i in 0...28) {
			var ai = a[i];
			for (j in 0...28) t[i + j] += ai * b[j];
		}
		var o = feZero();
		for (i in 0...14) {
			var t2 = t[i + 28];
			var t3 = t[i + 42];
			o[i] = t[i] + t2 + t3;
			o[i + 14] = t[i + 14] + t2 + 2.0 * t3;
		}
		car(o);
		car(o);
		return o;
	}

	static inline function feSq(a:Fe448):Fe448
		return feMul(a, a);

	static function feMulSmall(a:Fe448, s:Float):Fe448 {
		var o = feZero();
		for (i in 0...28) o[i] = a[i] * s;
		car(o);
		car(o);
		return o;
	}

	static function sqMul(x:Fe448, n:Int, y:Fe448):Fe448 {
		var r = x;
		for (_ in 0...n) r = feSq(r);
		return feMul(r, y);
	}

	// a^((p - 3) / 4) = a^(2^446 - 2^222 - 1) via short addition chain
	static function fePowP34(a:Fe448):Fe448 {
		var x2 = feMul(feSq(a), a);
		var x3 = feMul(feSq(x2), a);
		var x6 = sqMul(x3, 3, x3);
		var x12 = sqMul(x6, 6, x6);
		var x13 = feMul(feSq(x12), a);
		var x26 = sqMul(x13, 13, x13);
		var x27 = feMul(feSq(x26), a);
		var x54 = sqMul(x27, 27, x27);
		var x55 = feMul(feSq(x54), a);
		var x110 = sqMul(x55, 55, x55);
		var x111 = feMul(feSq(x110), a);
		var x222 = sqMul(x111, 111, x111);
		var x223 = feMul(feSq(x222), a);
		return sqMul(x223, 223, x222);
	}

	// a^(p - 2) = (a^((p - 3) / 4))^4 * a
	static function feInv(a:Fe448):Fe448 {
		var r = fePowP34(a);
		r = feSq(r);
		r = feSq(r);
		return feMul(r, a);
	}

	static function feIsZero(a:Fe448):Bool {
		var b = fePack(a);
		var acc = 0;
		for (i in 0...56) acc |= b.get(i);
		return acc == 0;
	}

	static function feEquals(a:Fe448, b:Fe448):Bool
		return feIsZero(feSub(a, b));

	static function getD():Fe448 {
		if (cachedD == null) cachedD = feFromBeHex(D_HEX);
		return cachedD;
	}

	static function getBasePoint():Point448 {
		if (cachedB == null) {
			cachedB = {x: feFromBeHex(BX_HEX), y: feFromBeHex(BY_HEX), z: feOne()};
		}
		return cachedB;
	}

	static function getL():Vector<Int> {
		if (cachedL == null) cachedL = Rsa.fromBytes(Bytes.ofHex(L_HEX));
		return cachedL;
	}

	// ---- X448 (RFC 7748) ----

	static function cswap(swap:Int, a:Fe448, b:Fe448):Void {
		if (swap == 0) return;
		for (i in 0...28) {
			var tmp = a[i];
			a[i] = b[i];
			b[i] = tmp;
		}
	}

	public static function x448ScalarMult(scalar:Bytes, uCoord:Bytes):Bytes {
		if (scalar.length != 56 || uCoord.length != 56) throw CryptoError.dataError("Invalid X448 key length");
		var k = Bytes.alloc(56);
		k.blit(0, scalar, 0, 56);
		k.set(0, k.get(0) & 252);
		k.set(55, k.get(55) | 128);

		var x1 = feUnpack(uCoord);
		var x2 = feOne();
		var z2 = feZero();
		var x3 = feCopy(x1);
		var z3 = feOne();
		var swap = 0;

		var pos = 447;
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
			z2 = feMul(e, feAdd(aa, feMulSmall(e, 39081.0)));
			pos--;
		}
		cswap(swap, x2, x3);
		cswap(swap, z2, z3);
		return fePack(feMul(x2, feInv(z2)));
	}

	public static function x448PublicFromPrivate(privateRaw:Bytes):Bytes {
		var base = Bytes.alloc(56);
		base.set(0, 5);
		return x448ScalarMult(privateRaw, base);
	}

	public static function x448Generate():CryptoBackend.RawKeyPair {
		var priv = Entropy.bytes(56);
		var pub = x448PublicFromPrivate(priv);
		return {publicKey: pub, privateKey: priv};
	}

	public static function x448Derive(privateRaw:Bytes, publicRaw:Bytes):Bytes {
		var secret = x448ScalarMult(privateRaw, publicRaw);
		var acc = 0;
		for (i in 0...56) acc |= secret.get(i);
		if (acc == 0) throw CryptoError.operationError("X448 derived shared secret is all zeros");
		return secret;
	}

	// ---- Ed448 (RFC 8032 §5.2) ----

	static inline function pointIdentity():Point448
		return {x: feZero(), y: feOne(), z: feOne()};

	// Complete unified addition on untwisted Edwards curve (x^2 + y^2 = 1 + d x^2 y^2)
	static function pointAdd(p:Point448, q:Point448):Point448 {
		var a = feMul(p.z, q.z);
		var b = feSq(a);
		var c = feMul(p.x, q.x);
		var d = feMul(p.y, q.y);
		var e = feMul(getD(), feMul(c, d));
		var f = feSub(b, e);
		var g = feAdd(b, e);
		var h = feMul(feAdd(p.x, p.y), feAdd(q.x, q.y));
		return {
			x: feMul(feMul(a, f), feSub(feSub(h, c), d)),
			y: feMul(feMul(a, g), feSub(d, c)),
			z: feMul(f, g)
		};
	}

	static function pointDouble(p:Point448):Point448 {
		var b = feSq(feAdd(p.x, p.y));
		var c = feSq(p.x);
		var d = feSq(p.y);
		var e = feAdd(c, d);
		var h = feSq(p.z);
		var j = feSub(e, feAdd(h, h));
		return {
			x: feMul(feSub(b, e), j),
			y: feMul(e, feSub(c, d)),
			z: feMul(e, j)
		};
	}

	static function pointScalarMult(p:Point448, scalarLe:Bytes):Point448 {
		var r = pointIdentity();
		var q = p;
		// Find highest non-zero byte to skip leading zeros
		var topByte = scalarLe.length - 1;
		while (topByte > 0 && scalarLe.get(topByte) == 0) topByte--;
		for (byteIdx in 0...topByte + 1) {
			var byte = scalarLe.get(byteIdx);
			var maxBit = byteIdx == topByte ? 8 : 8;
			for (bit in 0...maxBit) {
				if ((byte >> bit) & 1 != 0) r = pointAdd(r, q);
				q = pointDouble(q);
			}
		}
		return r;
	}

	static function pointEncode(p:Point448):Bytes {
		var zInv = feInv(p.z);
		var x = feMul(p.x, zInv);
		var y = feMul(p.y, zInv);
		var yBytes = fePack(y);
		var xBytes = fePack(x);
		var out = Bytes.alloc(57);
		out.blit(0, yBytes, 0, 56);
		out.set(56, (xBytes.get(0) & 1) << 7);
		return out;
	}

	static function isCanonicalY(b:Bytes):Bool {
		// p in LE: bytes 0..27 = 0xff, byte 28 = 0xfe, bytes 29..55 = 0xff
		var i = 55;
		while (i >= 29) {
			if (b.get(i) < 0xff) return true;
			i--;
		}
		var b28 = b.get(28);
		if (b28 < 0xfe) return true;
		if (b28 > 0xfe) return false;
		i = 27;
		while (i >= 0) {
			if (b.get(i) < 0xff) return true;
			i--;
		}
		return false;
	}

	static function pointDecode(b:Bytes):Null<Point448> {
		if (b.length != 57) return null;
		var top = b.get(56);
		if ((top & 0x7f) != 0) return null;
		var sign = (top >> 7) & 1;
		if (!isCanonicalY(b)) return null;
		var y = feUnpack(b);
		var y2 = feSq(y);
		var u = feSub(y2, feOne());
		var v = feSub(feMul(getD(), y2), feOne());
		var u2 = feSq(u);
		var u3 = feMul(u2, u);
		var u5 = feMul(u3, u2);
		var v2 = feSq(v);
		var v3 = feMul(v2, v);
		var x = feMul(feMul(u3, v), fePowP34(feMul(u5, v3)));
		if (!feEquals(feMul(v, feSq(x)), u)) return null;
		if (feIsZero(x)) {
			if (sign == 1) return null;
		} else {
			var xBytes = fePack(x);
			if ((xBytes.get(0) & 1) != sign) x = feNeg(x);
		}
		return {x: x, y: y, z: feOne()};
	}

	static function pointEquals(p:Point448, q:Point448):Bool
		return feEquals(feMul(p.x, q.z), feMul(q.x, p.z)) && feEquals(feMul(p.y, q.z), feMul(q.y, p.z));

	static function isSmallOrder(p:Point448):Bool {
		// Cofactor of Ed448 is 4: small-order iff 4*P == identity (0, 1, 1)
		var p4 = pointDouble(pointDouble(p));
		return feIsZero(p4.x);
	}

	static function leToBig(le:Bytes):Vector<Int> {
		var be = Bytes.alloc(le.length);
		for (i in 0...le.length) be.set(i, le.get(le.length - 1 - i));
		return Rsa.fromBytes(be);
	}

	static function bigToLe57(v:Vector<Int>):Bytes {
		var be = Rsa.toBytes(v, 57);
		var le = Bytes.alloc(57);
		for (i in 0...57) le.set(i, be.get(56 - i));
		return le;
	}

	static function dom4(ctx:Null<Bytes>):Bytes {
		var c = ctx ?? Bytes.alloc(0);
		if (c.length > 255) throw CryptoError.operationError("Ed448 context length must not exceed 255 bytes");
		var out = Bytes.alloc(10 + c.length);
		// "SigEd448"
		out.set(0, 0x53); out.set(1, 0x69); out.set(2, 0x67); out.set(3, 0x45);
		out.set(4, 0x64); out.set(5, 0x34); out.set(6, 0x34); out.set(7, 0x38);
		out.set(8, 0); // phflag = 0 (pure Ed448)
		out.set(9, c.length);
		if (c.length > 0) out.blit(10, c, 0, c.length);
		return out;
	}

	static function clampEd448Scalar(h:Bytes):Bytes {
		var a = Bytes.alloc(57);
		a.blit(0, h, 0, 57);
		a.set(0, a.get(0) & 252);
		a.set(55, a.get(55) | 128);
		a.set(56, 0);
		return a;
	}

	static function concatBytes(parts:Array<Bytes>):Bytes {
		var total = 0;
		for (p in parts) total += p.length;
		var out = Bytes.alloc(total);
		var pos = 0;
		for (p in parts) {
			if (p.length > 0) {
				out.blit(pos, p, 0, p.length);
				pos += p.length;
			}
		}
		return out;
	}

	public static function ed448PublicFromPrivate(privateRaw:Bytes):Bytes {
		if (privateRaw.length != 57) throw CryptoError.dataError("Invalid Ed448 private key length");
		var h = Keccak.shake256(privateRaw, 114);
		var a = clampEd448Scalar(h);
		return pointEncode(pointScalarMult(getBasePoint(), a));
	}

	public static function ed448Generate():CryptoBackend.RawKeyPair {
		var priv = Entropy.bytes(57);
		var pub = ed448PublicFromPrivate(priv);
		return {publicKey: pub, privateKey: priv};
	}

	public static function ed448Sign(privateRaw:Bytes, data:Bytes, ?context:Null<Bytes>):Bytes {
		if (privateRaw.length != 57) throw CryptoError.dataError("Invalid Ed448 private key length");
		var d4 = dom4(context);
		var l = getL();
		var h = Keccak.shake256(privateRaw, 114);
		var aBytes = clampEd448Scalar(h);
		var prefix = h.sub(57, 57);
		var pubBytes = pointEncode(pointScalarMult(getBasePoint(), aBytes));

		var rHash = Keccak.shake256(concatBytes([d4, prefix, data]), 114);
		var rBig = Rsa.mod(leToBig(rHash), l);
		var rBytes = pointEncode(pointScalarMult(getBasePoint(), bigToLe57(rBig)));

		var kHash = Keccak.shake256(concatBytes([d4, rBytes, pubBytes, data]), 114);
		var kBig = Rsa.mod(leToBig(kHash), l);
		var aBig = leToBig(aBytes);
		var sBig = Rsa.mod(Rsa.add(rBig, Rsa.mul(kBig, aBig)), l);
		var sBytes = bigToLe57(sBig);

		var sig = Bytes.alloc(114);
		sig.blit(0, rBytes, 0, 57);
		sig.blit(57, sBytes, 0, 57);
		return sig;
	}

	public static function ed448Verify(publicRaw:Bytes, signature:Bytes, data:Bytes, ?context:Null<Bytes>):Bool {
		var d4 = dom4(context);
		if (publicRaw.length != 57 || signature.length != 114) return false;
		var ptA = pointDecode(publicRaw);
		if (ptA == null || isSmallOrder(ptA)) return false;
		var rBytes = signature.sub(0, 57);
		var ptR = pointDecode(rBytes);
		if (ptR == null || isSmallOrder(ptR)) return false;
		var sBytes = signature.sub(57, 57);
		var l = getL();
		var sBig = leToBig(sBytes);
		if (Rsa.cmp(sBig, l) >= 0) return false;

		var kHash = Keccak.shake256(concatBytes([d4, rBytes, publicRaw, data]), 114);
		var kBig = Rsa.mod(leToBig(kHash), l);
		var lhs = pointScalarMult(getBasePoint(), sBytes);
		var rhs = pointAdd(ptR, pointScalarMult(ptA, bigToLe57(kBig)));
		return pointEquals(lhs, rhs);
	}
}
