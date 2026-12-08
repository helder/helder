package helder.web.crypto;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.web.crypto.Der;

// Neutral key-format, ASN.1/DER, JWK, Base64URL, and standard RFC/NIST mode
// compositions (HKDF, AES-GCM, AES-CTR, AES-KW, RSA-PSS, RSA-OAEP) built over
// the platform's system crypto primitives.
class KeyFormat {
	public static inline var OID_RSA = "1.2.840.113549.1.1.1";
	public static inline var OID_EC_PUBLIC = "1.2.840.10045.2.1";
	public static inline var OID_P256 = "1.2.840.10045.3.1.7";
	public static inline var OID_P384 = "1.3.132.0.34";
	public static inline var OID_P521 = "1.3.132.0.35";
	public static inline var OID_X25519 = "1.3.101.110";
	public static inline var OID_X448 = "1.3.101.111";
	public static inline var OID_ED25519 = "1.3.101.112";
	public static inline var OID_ED448 = "1.3.101.113";
	public static inline var OID_ML_KEM_512 = "2.16.840.1.101.3.4.4.1";
	public static inline var OID_ML_KEM_768 = "2.16.840.1.101.3.4.4.2";
	public static inline var OID_ML_KEM_1024 = "2.16.840.1.101.3.4.4.3";

	public static function mlKemOid(name:String):String
		return switch name {
			case "ML-KEM-512": OID_ML_KEM_512;
			case "ML-KEM-768": OID_ML_KEM_768;
			case "ML-KEM-1024": OID_ML_KEM_1024;
			case _: throw CryptoError.notSupported('Unsupported ML-KEM algorithm: $name');
		}

	public static function hashLength(hash:String):Int
		return switch hash {
			case "SHA-1": 20;
			case "SHA-256": 32;
			case "SHA-384": 48;
			case "SHA-512": 64;
			case _: throw CryptoError.notSupported('Unsupported digest algorithm: $hash');
		}

	public static function hashBlockBits(hash:String):Int
		return switch hash {
			case "SHA-1" | "SHA-256": 512;
			case "SHA-384" | "SHA-512": 1024;
			case _: throw CryptoError.notSupported('Unsupported digest algorithm: $hash');
		}

	public static function curveCoordBytes(curve:String):Int
		return switch curve {
			case "P-256": 32;
			case "P-384": 48;
			case "P-521": 66;
			case _: throw CryptoError.notSupported('Unsupported named curve: $curve');
		}

	public static function curveBits(curve:String):Int
		return switch curve {
			case "P-256": 256;
			case "P-384": 384;
			case "P-521": 521;
			case _: throw CryptoError.notSupported('Unsupported named curve: $curve');
		}

	public static function curveOid(curve:String):String
		return switch curve {
			case "P-256": OID_P256;
			case "P-384": OID_P384;
			case "P-521": OID_P521;
			case _: throw CryptoError.notSupported('Unsupported named curve: $curve');
		}

	// ---- Constant-time byte comparison ----

	public static function constantTimeEquals(a:Bytes, b:Bytes):Bool {
		if (a.length != b.length) return false;
		var diff = 0;
		for (i in 0...a.length) diff |= a.get(i) ^ b.get(i);
		return diff == 0;
	}

	// ---- Base64URL (RFC 4648 §5, no padding) ----

	public static function b64UrlEncode(b:Bytes):String {
		var s = Base64.encode(b);
		s = StringTools.replace(s, "+", "-");
		s = StringTools.replace(s, "/", "_");
		while (s.length > 0 && s.charCodeAt(s.length - 1) == "=".code) s = s.substr(0, s.length - 1);
		return s;
	}

	public static function b64UrlDecode(s:String):Bytes {
		if (s == null) throw CryptoError.dataError("Missing base64url string");
		var n = s.length;
		if (n % 4 == 1) throw CryptoError.dataError("Invalid base64url length");
		var buf = new StringBuf();
		for (i in 0...n) {
			var c = StringTools.fastCodeAt(s, i);
			if ((c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57)) buf.addChar(c)
			else if (c == 45) buf.addChar(43) // - -> +
			else if (c == 95) buf.addChar(47) // _ -> /
			else throw CryptoError.dataError("Invalid base64url character");
		}
		var rem = n % 4;
		if (rem == 2) buf.add("==") else if (rem == 3) buf.add("=");
		return try Base64.decode(buf.toString(), true) catch (_:Dynamic) throw CryptoError.dataError("Invalid base64url data");
	}

	// ---- DER helpers ----

	public static inline function octetString(b:Bytes):Bytes
		return Der.tlv(0x04, b);

	public static inline function nullTlv():Bytes
		return Der.tlv(0x05, Bytes.alloc(0));

	public static function derRead(b:Bytes, at:Int):DerNode
		return try Der.read(b, at) catch (_:Dynamic) throw CryptoError.dataError("Invalid ASN.1 DER structure");

	public static function derChildren(b:Bytes, node:DerNode):Array<DerNode>
		return try Der.children(b, node) catch (_:Dynamic) throw CryptoError.dataError("Invalid ASN.1 DER children");

	public static function readOid(b:Bytes, node:DerNode):String {
		if (node.tag != 0x06 || node.end <= node.start) throw CryptoError.dataError("Expected DER OID");
		var first = b.get(node.start);
		var parts = [Std.int(first / 40), first % 40];
		var i = node.start + 1;
		while (i < node.end) {
			var v = 0;
			var more = true;
			while (more) {
				if (i >= node.end) throw CryptoError.dataError("Truncated DER OID");
				var byte = b.get(i++);
				v = (v << 7) | (byte & 0x7f);
				more = (byte & 0x80) != 0;
			}
			parts.push(v);
		}
		return parts.join(".");
	}

	public static function readUnsignedInt(b:Bytes, node:DerNode):Bytes {
		if (node.tag != 0x02 || node.end <= node.start) throw CryptoError.dataError("Expected DER INTEGER");
		var s = node.start;
		if (b.get(s) & 0x80 != 0) throw CryptoError.dataError("Unexpected negative DER INTEGER");
		while (s < node.end - 1 && b.get(s) == 0) s++;
		return b.sub(s, node.end - s);
	}

	public static function readBitString(b:Bytes, node:DerNode):Bytes {
		if (node.tag != 0x03 || node.end <= node.start) throw CryptoError.dataError("Expected DER BIT STRING");
		if (b.get(node.start) != 0) throw CryptoError.dataError("Unsupported unused bits in DER BIT STRING");
		return b.sub(node.start + 1, node.end - node.start - 1);
	}

	public static function bitLength(b:Bytes):Int {
		var i = 0;
		while (i < b.length && b.get(i) == 0) i++;
		if (i == b.length) return 0;
		var top = b.get(i), bits = 0;
		while (top > 0) {
			bits++;
			top >>= 1;
		}
		return (b.length - i - 1) * 8 + bits;
	}

	public static function padLeft(b:Bytes, len:Int):Bytes {
		var s = 0;
		while (s < b.length && b.get(s) == 0) s++;
		var n = b.length - s;
		if (n > len) throw CryptoError.dataError('Value too large for $len bytes');
		var out = Bytes.alloc(len);
		if (n > 0) out.blit(len - n, b, s, n);
		return out;
	}

	static function stripLeadingZeros(b:Bytes):Bytes {
		var s = 0;
		while (s < b.length - 1 && b.get(s) == 0) s++;
		return s == 0 ? b : b.sub(s, b.length - s);
	}

	// ---- RSA key formats ----

	public static function rsaPublicToSpki(pkcs1:Bytes):Bytes
		return Der.seq([Der.seq([Der.oid(OID_RSA), nullTlv()]), Der.bitString(pkcs1)]);

	public static function rsaSpkiToPublic(spki:Bytes):Bytes {
		var root = derRead(spki, 0);
		if (root.tag != 0x30 || root.end != spki.length) throw CryptoError.dataError("Invalid SPKI");
		var parts = derChildren(spki, root);
		if (parts.length != 2 || parts[0].tag != 0x30) throw CryptoError.dataError("Invalid SPKI structure");
		var algParts = derChildren(spki, parts[0]);
		if (algParts.length < 1 || readOid(spki, algParts[0]) != OID_RSA) throw CryptoError.dataError("SPKI is not an RSA key");
		var pkcs1 = readBitString(spki, parts[1]);
		rsaPublicInfo(pkcs1);
		return pkcs1;
	}

	public static function rsaPrivateToPkcs8(pkcs1:Bytes):Bytes
		return Der.seq([Der.small(0), Der.seq([Der.oid(OID_RSA), nullTlv()]), octetString(pkcs1)]);

	public static function rsaPkcs8ToPrivate(pkcs8:Bytes):Bytes {
		var root = derRead(pkcs8, 0);
		if (root.tag != 0x30 || root.end != pkcs8.length) throw CryptoError.dataError("Invalid PKCS#8");
		var parts = derChildren(pkcs8, root);
		if (parts.length < 3 || parts[1].tag != 0x30 || parts[2].tag != 0x04) throw CryptoError.dataError("Invalid PKCS#8 structure");
		var algParts = derChildren(pkcs8, parts[1]);
		if (algParts.length < 1 || readOid(pkcs8, algParts[0]) != OID_RSA) throw CryptoError.dataError("PKCS#8 is not an RSA key");
		var pkcs1 = pkcs8.sub(parts[2].start, parts[2].end - parts[2].start);
		rsaPrivateInfo(pkcs1);
		return pkcs1;
	}

	public static function rsaPublicInfo(pkcs1:Bytes):RsaPublicInfo {
		var root = derRead(pkcs1, 0);
		if (root.tag != 0x30 || root.end != pkcs1.length) throw CryptoError.dataError("Invalid RSAPublicKey DER");
		var parts = derChildren(pkcs1, root);
		if (parts.length != 2) throw CryptoError.dataError("Invalid RSAPublicKey fields");
		var n = readUnsignedInt(pkcs1, parts[0]);
		var e = readUnsignedInt(pkcs1, parts[1]);
		return {modulusLength: bitLength(n), publicExponent: e, n: n, e: e};
	}

	public static function rsaPrivateInfo(pkcs1:Bytes):RsaPrivateInfo {
		var root = derRead(pkcs1, 0);
		if (root.tag != 0x30 || root.end != pkcs1.length) throw CryptoError.dataError("Invalid RSAPrivateKey DER");
		var parts = derChildren(pkcs1, root);
		if (parts.length < 9) throw CryptoError.dataError("Invalid RSAPrivateKey fields");
		var n = readUnsignedInt(pkcs1, parts[1]);
		var e = readUnsignedInt(pkcs1, parts[2]);
		var d = readUnsignedInt(pkcs1, parts[3]);
		var p = readUnsignedInt(pkcs1, parts[4]);
		var q = readUnsignedInt(pkcs1, parts[5]);
		var dp = readUnsignedInt(pkcs1, parts[6]);
		var dq = readUnsignedInt(pkcs1, parts[7]);
		var qi = readUnsignedInt(pkcs1, parts[8]);
		return {modulusLength: bitLength(n), publicExponent: e, n: n, e: e, d: d, p: p, q: q, dp: dp, dq: dq, qi: qi};
	}

	public static function jwkRsaAlg(algo:String, hash:String):String {
		var num = switch hash {
			case "SHA-1": "1";
			case "SHA-256": "256";
			case "SHA-384": "384";
			case "SHA-512": "512";
			case _: "";
		}
		return switch algo {
			case "RSASSA-PKCS1-v1_5": "RS" + num;
			case "RSA-PSS": "PS" + num;
			case "RSA-OAEP": hash == "SHA-1" ? "RSA-OAEP" : "RSA-OAEP-" + num;
			case _: "";
		}
	}

	public static function rsaPublicToJwk(pkcs1:Bytes, algo:String, hash:String, ext:Bool, ops:Array<String>):Dynamic {
		var info = rsaPublicInfo(pkcs1);
		return {
			kty: "RSA",
			n: b64UrlEncode(info.n),
			e: b64UrlEncode(info.e),
			alg: jwkRsaAlg(algo, hash),
			ext: ext,
			key_ops: ops.copy()
		};
	}

	public static function rsaPrivateToPublic(pkcs1Priv:Bytes):Bytes {
		var info = rsaPrivateInfo(pkcs1Priv);
		return Der.seq([Der.integer(info.n), Der.integer(info.e)]);
	}

	public static function rsaPrivateToJwk(pkcs1:Bytes, algo:String, hash:String, ext:Bool, ops:Array<String>):Dynamic {
		var info = rsaPrivateInfo(pkcs1);
		return {
			kty: "RSA",
			n: b64UrlEncode(info.n),
			e: b64UrlEncode(info.e),
			d: b64UrlEncode(info.d),
			p: b64UrlEncode(info.p),
			q: b64UrlEncode(info.q),
			dp: b64UrlEncode(info.dp),
			dq: b64UrlEncode(info.dq),
			qi: b64UrlEncode(info.qi),
			alg: jwkRsaAlg(algo, hash),
			ext: ext,
			key_ops: ops.copy()
		};
	}

	public static function rsaJwkToKey(jwk:Dynamic):{isPrivate:Bool, pkcs1:Bytes, modulusLength:Int, publicExponent:Bytes} {
		var kty:Null<String> = Reflect.field(jwk, "kty");
		if (kty != "RSA") throw CryptoError.dataError('Expected JWK kty "RSA"');
		var nStr:Null<String> = Reflect.field(jwk, "n");
		var eStr:Null<String> = Reflect.field(jwk, "e");
		if (nStr == null || eStr == null) throw CryptoError.dataError("RSA JWK missing n or e");
		var n = stripLeadingZeros(b64UrlDecode(nStr));
		var e = stripLeadingZeros(b64UrlDecode(eStr));
		var dStr:Null<String> = Reflect.field(jwk, "d");
		if (dStr == null) {
			var pkcs1 = Der.seq([Der.integer(n), Der.integer(e)]);
			return {isPrivate: false, pkcs1: pkcs1, modulusLength: bitLength(n), publicExponent: e};
		}
		var pStr:Null<String> = Reflect.field(jwk, "p");
		var qStr:Null<String> = Reflect.field(jwk, "q");
		var dpStr:Null<String> = Reflect.field(jwk, "dp");
		var dqStr:Null<String> = Reflect.field(jwk, "dq");
		var qiStr:Null<String> = Reflect.field(jwk, "qi");
		if (pStr == null || qStr == null || dpStr == null || dqStr == null || qiStr == null)
			throw CryptoError.dataError("RSA private JWK missing CRT parameters");
		var d = stripLeadingZeros(b64UrlDecode(dStr));
		var p = stripLeadingZeros(b64UrlDecode(pStr));
		var q = stripLeadingZeros(b64UrlDecode(qStr));
		var dp = stripLeadingZeros(b64UrlDecode(dpStr));
		var dq = stripLeadingZeros(b64UrlDecode(dqStr));
		var qi = stripLeadingZeros(b64UrlDecode(qiStr));
		var pkcs1 = Der.seq([Der.small(0), Der.integer(n), Der.integer(e), Der.integer(d), Der.integer(p), Der.integer(q), Der.integer(dp), Der.integer(dq),
			Der.integer(qi)]);
		return {isPrivate: true, pkcs1: pkcs1, modulusLength: bitLength(n), publicExponent: e};
	}

	// ---- EC key formats (X9.63: pub = 04||X||Y, priv = 04||X||Y||d) ----

	static function ecCurveParams(curve:String):EcCurve {
		return switch curve {
			case "P-256": {
				p: Rsa.fromBytes(Bytes.ofHex("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff")),
				b: Rsa.fromBytes(Bytes.ofHex("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b")),
				n: Rsa.fromBytes(Bytes.ofHex("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")),
				gx: Rsa.fromBytes(Bytes.ofHex("6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296")),
				gy: Rsa.fromBytes(Bytes.ofHex("4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5")),
				sqrtExp: Rsa.fromBytes(Bytes.ofHex("3fffffffc0000000400000000000000000000000400000000000000000000000")),
				coord: 32
			};
			case "P-384": {
				p: Rsa.fromBytes(Bytes.ofHex("fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff")),
				b: Rsa.fromBytes(Bytes.ofHex("b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef")),
				n: Rsa.fromBytes(Bytes.ofHex("ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973")),
				gx: Rsa.fromBytes(Bytes.ofHex("aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7")),
				gy: Rsa.fromBytes(Bytes.ofHex("3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f")),
				sqrtExp: Rsa.fromBytes(Bytes.ofHex("3fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffbfffffffc00000000000000040000000")),
				coord: 48
			};
			case "P-521": {
				p: Rsa.fromBytes(Bytes.ofHex("01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff")),
				b: Rsa.fromBytes(Bytes.ofHex("0051953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00")),
				n: Rsa.fromBytes(Bytes.ofHex("01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409")),
				gx: Rsa.fromBytes(Bytes.ofHex("00c6858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dbaa14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66")),
				gy: Rsa.fromBytes(Bytes.ofHex("011839296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650")),
				sqrtExp: Rsa.fromBytes(Bytes.ofHex("008000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000")),
				coord: 66
			};
			case _: throw CryptoError.notSupported('Unsupported named curve: $curve');
		}
	}

	static inline function fpAdd(a:haxe.ds.Vector<Int>, b:haxe.ds.Vector<Int>, p:haxe.ds.Vector<Int>):haxe.ds.Vector<Int> {
		var s = Rsa.add(a, b);
		return Rsa.cmp(s, p) >= 0 ? Rsa.sub(s, p) : s;
	}

	static inline function fpSub(a:haxe.ds.Vector<Int>, b:haxe.ds.Vector<Int>, p:haxe.ds.Vector<Int>):haxe.ds.Vector<Int>
		return Rsa.cmp(a, b) >= 0 ? Rsa.sub(a, b) : Rsa.sub(Rsa.add(a, p), b);

	static inline function fpMul(a:haxe.ds.Vector<Int>, b:haxe.ds.Vector<Int>, p:haxe.ds.Vector<Int>):haxe.ds.Vector<Int>
		return Rsa.mod(Rsa.mul(a, b), p);

	static function fpInv(a:haxe.ds.Vector<Int>, p:haxe.ds.Vector<Int>):haxe.ds.Vector<Int> {
		var two = Rsa.fromBytes(Bytes.ofHex("02"));
		return Rsa.modPow(a, Rsa.sub(p, two), p);
	}

	// Decode uncompressed (04||X||Y) or compressed (02/03||X) SEC1 EC public point into uncompressed X9.63 (04||X||Y).
	public static function ecDecodePoint(curve:String, raw:Bytes):Bytes {
		var cp = ecCurveParams(curve);
		var coord = cp.coord;
		if (raw.length == 1 + 2 * coord && raw.get(0) == 4) {
			var x = Rsa.fromBytes(raw.sub(1, coord));
			var y = Rsa.fromBytes(raw.sub(1 + coord, coord));
			if (Rsa.cmp(x, cp.p) >= 0 || Rsa.cmp(y, cp.p) >= 0) throw CryptoError.dataError("EC point coordinate out of range");
			// Verify y^2 == x^3 - 3x + b (mod p)
			var lhs = fpMul(y, y, cp.p);
			var x2 = fpMul(x, x, cp.p);
			var x3 = fpMul(x2, x, cp.p);
			var x3m = fpAdd(fpAdd(x, x, cp.p), x, cp.p);
			var rhs = fpAdd(fpSub(x3, x3m, cp.p), cp.b, cp.p);
			if (Rsa.cmp(lhs, rhs) != 0) throw CryptoError.dataError("EC point is not on curve");
			return raw.sub(0, raw.length);
		}
		if (raw.length == 1 + coord && (raw.get(0) == 2 || raw.get(0) == 3)) {
			var parity = raw.get(0) & 1;
			var xBytes = raw.sub(1, coord);
			var x = Rsa.fromBytes(xBytes);
			if (Rsa.cmp(x, cp.p) >= 0) throw CryptoError.dataError("EC compressed point x out of range");
			var x2 = fpMul(x, x, cp.p);
			var x3 = fpMul(x2, x, cp.p);
			var threeX = fpAdd(fpAdd(x, x, cp.p), x, cp.p);
			var rhs = fpAdd(fpSub(x3, threeX, cp.p), cp.b, cp.p);
			var y = Rsa.modPow(rhs, cp.sqrtExp, cp.p);
			if (Rsa.cmp(fpMul(y, y, cp.p), rhs) != 0) throw CryptoError.dataError("EC compressed point is not on curve");
			if ((y[0] & 1) != parity) y = fpSub(cp.p, y, cp.p);
			var yBytes = Rsa.toBytes(y, coord);
			var out = Bytes.alloc(1 + 2 * coord);
			out.set(0, 4);
			out.blit(1, xBytes, 0, coord);
			out.blit(1 + coord, yBytes, 0, coord);
			return out;
		}
		throw CryptoError.dataError("Invalid EC point format");
	}

	static var ecWindowCache:Map<String, Array<{x:haxe.ds.Vector<Int>, y:haxe.ds.Vector<Int>}>> = new Map();
	static final BI_ZERO = Rsa.fromBytes(Bytes.ofHex("00"));
	static final BI_ONE = Rsa.fromBytes(Bytes.ofHex("01"));

	static inline function ecDouble(rx:haxe.ds.Vector<Int>, ry:haxe.ds.Vector<Int>, rz:haxe.ds.Vector<Int>, p:haxe.ds.Vector<Int>):{x:haxe.ds.Vector<Int>, y:haxe.ds.Vector<Int>, z:haxe.ds.Vector<Int>} {
		var delta = fpMul(rz, rz, p);
		var gamma = fpMul(ry, ry, p);
		var beta = fpMul(rx, gamma, p);
		var t = fpMul(fpSub(rx, delta, p), fpAdd(rx, delta, p), p);
		var alpha = fpAdd(t, fpAdd(t, t, p), p);
		var beta2 = fpAdd(beta, beta, p);
		var beta4 = fpAdd(beta2, beta2, p);
		var beta8 = fpAdd(beta4, beta4, p);
		var nx = fpSub(fpMul(alpha, alpha, p), beta8, p);
		var yz = fpAdd(ry, rz, p);
		var nz = fpSub(fpSub(fpMul(yz, yz, p), gamma, p), delta, p);
		var g2 = fpMul(gamma, gamma, p);
		var g22 = fpAdd(g2, g2, p);
		var g24 = fpAdd(g22, g22, p);
		var g28 = fpAdd(g24, g24, p);
		var ny = fpSub(fpMul(alpha, fpSub(beta4, nx, p), p), g28, p);
		return {x: nx, y: ny, z: nz};
	}

	static function ecAddMixed(rx:haxe.ds.Vector<Int>, ry:haxe.ds.Vector<Int>, rz:haxe.ds.Vector<Int>, ax:haxe.ds.Vector<Int>, ay:haxe.ds.Vector<Int>, p:haxe.ds.Vector<Int>):{inf:Bool, x:haxe.ds.Vector<Int>, y:haxe.ds.Vector<Int>, z:haxe.ds.Vector<Int>} {
		var z1z1 = fpMul(rz, rz, p);
		var u2 = fpMul(ax, z1z1, p);
		var s2 = fpMul(ay, fpMul(rz, z1z1, p), p);
		if (Rsa.cmp(rx, u2) == 0) {
			if (Rsa.cmp(ry, s2) == 0) {
				var d = ecDouble(rx, ry, rz, p);
				return {inf: false, x: d.x, y: d.y, z: d.z};
			}
			return {inf: true, x: BI_ZERO, y: BI_ONE, z: BI_ZERO};
		}
		var h = fpSub(u2, rx, p);
		var hh = fpMul(h, h, p);
		var hh2 = fpAdd(hh, hh, p);
		var i = fpAdd(hh2, hh2, p);
		var j = fpMul(h, i, p);
		var r = fpSub(s2, ry, p);
		r = fpAdd(r, r, p);
		var v = fpMul(rx, i, p);
		var nx = fpSub(fpSub(fpMul(r, r, p), j, p), fpAdd(v, v, p), p);
		var y1j = fpMul(ry, j, p);
		var ny = fpSub(fpMul(r, fpSub(v, nx, p), p), fpAdd(y1j, y1j, p), p);
		var z1h = fpAdd(rz, h, p);
		var nz = fpSub(fpSub(fpMul(z1h, z1h, p), z1z1, p), hh, p);
		return {inf: false, x: nx, y: ny, z: nz};
	}

	static function ecWindowTable(curve:String):Array<{x:haxe.ds.Vector<Int>, y:haxe.ds.Vector<Int>}> {
		var cached = ecWindowCache.get(curve);
		if (cached != null) return cached;
		var cp = ecCurveParams(curve);
		var p = cp.p;
		var tbl:Array<{x:haxe.ds.Vector<Int>, y:haxe.ds.Vector<Int>}> = [{x: BI_ZERO, y: BI_ZERO}, {x: cp.gx, y: cp.gy}];
		var cx = cp.gx, cy = cp.gy, cz = BI_ONE;
		for (k in 2...16) {
			var nxt = ecAddMixed(cx, cy, cz, cp.gx, cp.gy, p);
			cx = nxt.x; cy = nxt.y; cz = nxt.z;
			var zInv = fpInv(cz, p);
			var zInv2 = fpMul(zInv, zInv, p);
			var zInv3 = fpMul(zInv2, zInv, p);
			tbl.push({x: fpMul(cx, zInv2, p), y: fpMul(cy, zInv3, p)});
		}
		ecWindowCache.set(curve, tbl);
		return tbl;
	}

	// Derive uncompressed public key (04||X||Y) from private scalar d on NIST curves (a = -3) using 4-bit windowed mixed Jacobian-affine multiplication.
	public static function ecPublicFromPrivate(curve:String, dBytes:Bytes):Bytes {
		var cp = ecCurveParams(curve);
		var p = cp.p;
		var d = Rsa.fromBytes(dBytes);
		if (Rsa.cmp(d, BI_ZERO) <= 0 || Rsa.cmp(d, cp.n) >= 0) throw CryptoError.dataError("EC private scalar out of range");
		var tbl = ecWindowTable(curve);
		var rx = BI_ZERO, ry = BI_ONE, rz = BI_ZERO;
		var rInf = true;
		for (byteIdx in 0...dBytes.length) {
			var b = dBytes.get(byteIdx);
			for (half in 0...2) {
				var w = half == 0 ? (b >> 4) & 0xf : b & 0xf;
				if (!rInf) {
					var d1 = ecDouble(rx, ry, rz, p);
					var d2 = ecDouble(d1.x, d1.y, d1.z, p);
					var d3 = ecDouble(d2.x, d2.y, d2.z, p);
					var d4 = ecDouble(d3.x, d3.y, d3.z, p);
					rx = d4.x; ry = d4.y; rz = d4.z;
				}
				if (w != 0) {
					var pt = tbl[w];
					if (rInf) {
						rx = pt.x; ry = pt.y; rz = BI_ONE; rInf = false;
					} else {
						var res = ecAddMixed(rx, ry, rz, pt.x, pt.y, p);
						rInf = res.inf; rx = res.x; ry = res.y; rz = res.z;
					}
				}
			}
		}
		if (rInf || Rsa.cmp(rz, BI_ZERO) == 0) throw CryptoError.dataError("EC private key maps to point at infinity");
		var zInv = fpInv(rz, p);
		var zInv2 = fpMul(zInv, zInv, p);
		var zInv3 = fpMul(zInv2, zInv, p);
		var ax = fpMul(rx, zInv2, p);
		var ay = fpMul(ry, zInv3, p);
		var out = Bytes.alloc(1 + 2 * cp.coord);
		out.set(0, 4);
		out.blit(1, Rsa.toBytes(ax, cp.coord), 0, cp.coord);
		out.blit(1 + cp.coord, Rsa.toBytes(ay, cp.coord), 0, cp.coord);
		return out;
	}

	public static function ecPublicToSpki(curve:String, x963Pub:Bytes):Bytes {
		var coord = curveCoordBytes(curve);
		if (x963Pub.length != 1 + 2 * coord || x963Pub.get(0) != 4) throw CryptoError.dataError("Invalid EC public key");
		return Der.seq([Der.seq([Der.oid(OID_EC_PUBLIC), Der.oid(curveOid(curve))]), Der.bitString(x963Pub)]);
	}

	public static function ecSpkiToPublic(curve:String, spki:Bytes):Bytes {
		var root = derRead(spki, 0);
		if (root.tag != 0x30 || root.end != spki.length) throw CryptoError.dataError("Invalid EC SPKI");
		var parts = derChildren(spki, root);
		if (parts.length != 2 || parts[0].tag != 0x30) throw CryptoError.dataError("Invalid EC SPKI structure");
		var algParts = derChildren(spki, parts[0]);
		if (algParts.length != 2 || readOid(spki, algParts[0]) != OID_EC_PUBLIC || readOid(spki, algParts[1]) != curveOid(curve))
			throw CryptoError.dataError("EC SPKI curve mismatch");
		var raw = readBitString(spki, parts[1]);
		return ecDecodePoint(curve, raw);
	}

	public static function ecPrivateToPkcs8(curve:String, x963Priv:Bytes):Bytes {
		var coord = curveCoordBytes(curve);
		if (x963Priv.length != 1 + 3 * coord || x963Priv.get(0) != 4) throw CryptoError.dataError("Invalid EC private key");
		var pub = x963Priv.sub(0, 1 + 2 * coord);
		var d = x963Priv.sub(1 + 2 * coord, coord);
		var ecPriv = Der.seq([Der.small(1), octetString(d), Der.explicit(1, Der.bitString(pub))]);
		return Der.seq([Der.small(0), Der.seq([Der.oid(OID_EC_PUBLIC), Der.oid(curveOid(curve))]), octetString(ecPriv)]);
	}

	public static function ecPkcs8ToPrivate(curve:String, pkcs8:Bytes):Bytes {
		var coord = curveCoordBytes(curve);
		var root = derRead(pkcs8, 0);
		if (root.tag != 0x30 || root.end != pkcs8.length) throw CryptoError.dataError("Invalid EC PKCS#8");
		var parts = derChildren(pkcs8, root);
		if (parts.length < 3 || parts[1].tag != 0x30 || parts[2].tag != 0x04) throw CryptoError.dataError("Invalid EC PKCS#8 structure");
		var algParts = derChildren(pkcs8, parts[1]);
		if (algParts.length != 2 || readOid(pkcs8, algParts[0]) != OID_EC_PUBLIC || readOid(pkcs8, algParts[1]) != curveOid(curve))
			throw CryptoError.dataError("EC PKCS#8 curve mismatch");
		var ecBytes = pkcs8.sub(parts[2].start, parts[2].end - parts[2].start);
		var ecRoot = derRead(ecBytes, 0);
		if (ecRoot.tag != 0x30) throw CryptoError.dataError("Invalid ECPrivateKey");
		var ecParts = derChildren(ecBytes, ecRoot);
		if (ecParts.length < 2 || ecParts[1].tag != 0x04) throw CryptoError.dataError("Invalid ECPrivateKey fields");
		var d = padLeft(ecBytes.sub(ecParts[1].start, ecParts[1].end - ecParts[1].start), coord);
		var pub:Null<Bytes> = null;
		for (i in 2...ecParts.length) {
			if (ecParts[i].tag == 0xa1) {
				var inner = derChildren(ecBytes, ecParts[i]);
				if (inner.length == 1) pub = ecDecodePoint(curve, readBitString(ecBytes, inner[0]));
			}
		}
		if (pub == null) pub = ecPublicFromPrivate(curve, d);
		var out = Bytes.alloc(1 + 3 * coord);
		out.blit(0, pub, 0, 1 + 2 * coord);
		out.blit(1 + 2 * coord, d, 0, coord);
		return out;
	}

	public static function ecPublicToJwk(curve:String, x963Pub:Bytes, ext:Bool, ops:Array<String>):Dynamic {
		var coord = curveCoordBytes(curve);
		if (x963Pub.length != 1 + 2 * coord || x963Pub.get(0) != 4) throw CryptoError.dataError("Invalid EC public key");
		return {
			kty: "EC",
			crv: curve,
			x: b64UrlEncode(x963Pub.sub(1, coord)),
			y: b64UrlEncode(x963Pub.sub(1 + coord, coord)),
			ext: ext,
			key_ops: ops.copy()
		};
	}

	public static function ecPrivateToJwk(curve:String, x963Priv:Bytes, ext:Bool, ops:Array<String>):Dynamic {
		var coord = curveCoordBytes(curve);
		if (x963Priv.length != 1 + 3 * coord || x963Priv.get(0) != 4) throw CryptoError.dataError("Invalid EC private key");
		return {
			kty: "EC",
			crv: curve,
			x: b64UrlEncode(x963Priv.sub(1, coord)),
			y: b64UrlEncode(x963Priv.sub(1 + coord, coord)),
			d: b64UrlEncode(x963Priv.sub(1 + 2 * coord, coord)),
			ext: ext,
			key_ops: ops.copy()
		};
	}

	public static function ecJwkToKey(curve:String, jwk:Dynamic):{isPrivate:Bool, raw:Bytes} {
		var coord = curveCoordBytes(curve);
		var kty:Null<String> = Reflect.field(jwk, "kty");
		var crv:Null<String> = Reflect.field(jwk, "crv");
		if (kty != "EC" || crv != curve) throw CryptoError.dataError('Expected EC JWK for curve $curve');
		var xStr:Null<String> = Reflect.field(jwk, "x");
		var yStr:Null<String> = Reflect.field(jwk, "y");
		if (xStr == null || yStr == null) throw CryptoError.dataError("EC JWK missing x or y");
		var x = b64UrlDecode(xStr);
		var y = b64UrlDecode(yStr);
		if (x.length != coord || y.length != coord) throw CryptoError.dataError("Invalid EC JWK coordinate length");
		var dStr:Null<String> = Reflect.field(jwk, "d");
		if (dStr == null) {
			var out = Bytes.alloc(1 + 2 * coord);
			out.set(0, 4);
			out.blit(1, x, 0, coord);
			out.blit(1 + coord, y, 0, coord);
			return {isPrivate: false, raw: out};
		}
		var d = b64UrlDecode(dStr);
		if (d.length != coord) throw CryptoError.dataError("Invalid EC JWK private scalar length");
		var out = Bytes.alloc(1 + 3 * coord);
		out.set(0, 4);
		out.blit(1, x, 0, coord);
		out.blit(1 + coord, y, 0, coord);
		out.blit(1 + 2 * coord, d, 0, coord);
		return {isPrivate: true, raw: out};
	}

	// ---- OKP key formats (RFC 8410: Ed25519, X25519, Ed448, X448) ----

	public static function okpPublicToSpki(oid:String, keyLen:Int, raw:Bytes):Bytes {
		if (raw.length != keyLen) throw CryptoError.dataError('Invalid OKP public key length: expected $keyLen');
		return Der.seq([Der.seq([Der.oid(oid)]), Der.bitString(raw)]);
	}

	public static function okpSpkiToPublic(oid:String, keyLen:Int, spki:Bytes):Bytes {
		var root = derRead(spki, 0);
		if (root.tag != 0x30 || root.end != spki.length) throw CryptoError.dataError("Invalid OKP SPKI");
		var parts = derChildren(spki, root);
		if (parts.length != 2 || parts[0].tag != 0x30) throw CryptoError.dataError("Invalid OKP SPKI structure");
		var algParts = derChildren(spki, parts[0]);
		if (algParts.length != 1 || readOid(spki, algParts[0]) != oid) throw CryptoError.dataError("SPKI OID mismatch");
		var raw = readBitString(spki, parts[1]);
		if (raw.length != keyLen) throw CryptoError.dataError('Invalid OKP public key length: expected $keyLen');
		return raw;
	}

	public static function okpPrivateToPkcs8(oid:String, keyLen:Int, raw:Bytes):Bytes {
		if (raw.length != keyLen) throw CryptoError.dataError('Invalid OKP private key length: expected $keyLen');
		return Der.seq([Der.small(0), Der.seq([Der.oid(oid)]), octetString(octetString(raw))]);
	}

	public static function okpPkcs8ToPrivate(oid:String, keyLen:Int, pkcs8:Bytes):Bytes {
		var root = derRead(pkcs8, 0);
		if (root.tag != 0x30 || root.end != pkcs8.length) throw CryptoError.dataError("Invalid OKP PKCS#8");
		var parts = derChildren(pkcs8, root);
		if (parts.length < 3 || parts[0].tag != 0x02 || parts[1].tag != 0x30 || parts[2].tag != 0x04)
			throw CryptoError.dataError("Invalid OKP PKCS#8 structure");
		var verBytes = readUnsignedInt(pkcs8, parts[0]);
		if (verBytes.length != 1 || (verBytes.get(0) != 0 && verBytes.get(0) != 1))
			throw CryptoError.dataError("Unsupported OKP PKCS#8 version");
		var algParts = derChildren(pkcs8, parts[1]);
		if (algParts.length != 1 || readOid(pkcs8, algParts[0]) != oid) throw CryptoError.dataError("PKCS#8 OID mismatch");
		var innerBytes = pkcs8.sub(parts[2].start, parts[2].end - parts[2].start);
		var inner = derRead(innerBytes, 0);
		if (inner.tag != 0x04 || inner.end != innerBytes.length) throw CryptoError.dataError("Invalid OKP private key octet string");
		var raw = innerBytes.sub(inner.start, inner.end - inner.start);
		if (raw.length != keyLen) throw CryptoError.dataError('Invalid OKP private key length: expected $keyLen');
		return raw;
	}

	public static inline function ed25519PublicToSpki(raw:Bytes):Bytes
		return okpPublicToSpki(OID_ED25519, 32, raw);

	public static inline function ed25519SpkiToPublic(spki:Bytes):Bytes
		return okpSpkiToPublic(OID_ED25519, 32, spki);

	public static inline function ed25519PrivateToPkcs8(raw:Bytes):Bytes
		return okpPrivateToPkcs8(OID_ED25519, 32, raw);

	public static inline function ed25519Pkcs8ToPrivate(pkcs8:Bytes):Bytes
		return okpPkcs8ToPrivate(OID_ED25519, 32, pkcs8);

	// ---- ML-KEM PKCS#8 seed format (RFC 9935: PrivateKeyInfo with [0] IMPLICIT 64-byte seed) ----

	public static function mlKemPrivateToPkcs8(oid:String, seed:Bytes):Bytes {
		if (seed.length != 64) throw CryptoError.dataError("Invalid ML-KEM private seed length: expected 64");
		return Der.seq([Der.small(0), Der.seq([Der.oid(oid)]), octetString(Der.tlv(0x80, seed))]);
	}

	public static function mlKemPkcs8ToPrivate(oid:String, pkcs8:Bytes):Bytes {
		var root = derRead(pkcs8, 0);
		if (root.tag != 0x30 || root.end != pkcs8.length) throw CryptoError.dataError("Invalid ML-KEM PKCS#8");
		var parts = derChildren(pkcs8, root);
		if (parts.length < 3 || parts[0].tag != 0x02 || parts[1].tag != 0x30 || parts[2].tag != 0x04)
			throw CryptoError.dataError("Invalid ML-KEM PKCS#8 structure");
		var verBytes = readUnsignedInt(pkcs8, parts[0]);
		if (verBytes.length != 1 || (verBytes.get(0) != 0 && verBytes.get(0) != 1))
			throw CryptoError.dataError("Unsupported ML-KEM PKCS#8 version");
		var algParts = derChildren(pkcs8, parts[1]);
		if (algParts.length != 1 || readOid(pkcs8, algParts[0]) != oid) throw CryptoError.dataError("ML-KEM PKCS#8 OID mismatch");
		var innerBytes = pkcs8.sub(parts[2].start, parts[2].end - parts[2].start);
		var inner = derRead(innerBytes, 0);
		if (inner.tag != 0x80 || inner.end != innerBytes.length) throw CryptoError.dataError("Expected ML-KEM [0] seed in PKCS#8");
		var seed = innerBytes.sub(inner.start, inner.end - inner.start);
		if (seed.length != 64) throw CryptoError.dataError("Invalid ML-KEM seed length in PKCS#8");
		return seed;
	}

	// ---- Symmetric JWK ----

	public static function jwkSymmetricAlg(algo:String, hash:Null<String>, keyBits:Int):String
		return switch algo {
			case "HMAC":
				switch hash {
					case "SHA-1": "HS1";
					case "SHA-256": "HS256";
					case "SHA-384": "HS384";
					case "SHA-512": "HS512";
					case _: "";
				}
			case "AES-GCM": 'A${keyBits}GCM';
			case "AES-CBC": 'A${keyBits}CBC';
			case "AES-CTR": 'A${keyBits}CTR';
			case "AES-KW": 'A${keyBits}KW';
			case "AES-OCB": 'A${keyBits}OCB';
			case "KMAC128": "K128";
			case "KMAC256": "K256";
			case _: "";
		}

	public static function octToJwk(raw:Bytes, algo:String, hash:Null<String>, ext:Bool, ops:Array<String>):Dynamic {
		var alg = jwkSymmetricAlg(algo, hash, raw.length * 8);
		if (alg == "") return {
			kty: "oct",
			k: b64UrlEncode(raw),
			ext: ext,
			key_ops: ops.copy()
		};
		return {
			kty: "oct",
			k: b64UrlEncode(raw),
			alg: alg,
			ext: ext,
			key_ops: ops.copy()
		};
	}

	public static function octJwkToRaw(jwk:Dynamic, algo:String, hash:Null<String>):Bytes {
		var kty:Null<String> = Reflect.field(jwk, "kty");
		if (kty != "oct") throw CryptoError.dataError('Expected JWK kty "oct"');
		var kStr:Null<String> = Reflect.field(jwk, "k");
		if (kStr == null) throw CryptoError.dataError("Symmetric JWK missing k");
		var raw = b64UrlDecode(kStr);
		var alg:Null<String> = Reflect.field(jwk, "alg");
		if (alg != null) {
			var expected = jwkSymmetricAlg(algo, hash, raw.length * 8);
			if (expected != "" && alg != expected) throw CryptoError.dataError('JWK alg "$alg" does not match "$expected"');
		}
		return raw;
	}

	// ---- HKDF (RFC 5869) over system HMAC ----

	public static function hkdf(hmac:(String, Bytes, Bytes) -> Bytes, hash:String, ikm:Bytes, salt:Bytes, info:Bytes, lengthBytes:Int):Bytes {
		var hLen = hashLength(hash);
		if (lengthBytes < 0 || lengthBytes > 255 * hLen) throw CryptoError.operationError("HKDF derived length out of range");
		if (lengthBytes == 0) return Bytes.alloc(0);
		var actualSalt = salt.length > 0 ? salt : Bytes.alloc(hLen);
		var prk = hmac(hash, actualSalt, ikm);
		var n = Std.int((lengthBytes + hLen - 1) / hLen);
		var out = Bytes.alloc(lengthBytes);
		var prev = Bytes.alloc(0);
		var offset = 0;
		for (i in 1...n + 1) {
			var input = Bytes.alloc(prev.length + info.length + 1);
			if (prev.length > 0) input.blit(0, prev, 0, prev.length);
			if (info.length > 0) input.blit(prev.length, info, 0, info.length);
			input.set(prev.length + info.length, i);
			prev = hmac(hash, prk, input);
			var take = lengthBytes - offset < hLen ? lengthBytes - offset : hLen;
			out.blit(offset, prev, 0, take);
			offset += take;
		}
		return out;
	}

	// ---- AES-CTR (W3C WebCrypto §25) over system AES-ECB ----

	public static function aesCtr(aesEcb:(Bytes, Bytes) -> Bytes, key:Bytes, counter:Bytes, lengthBits:Int, data:Bytes):Bytes {
		if (counter.length != 16) throw CryptoError.operationError("AES-CTR counter must be 16 bytes");
		if (lengthBits < 1 || lengthBits > 128) throw CryptoError.operationError("AES-CTR length must be between 1 and 128");
		if (data.length == 0) return Bytes.alloc(0);
		var nBlocks = Std.int((data.length + 15) / 16);
		if (lengthBits < 31 && nBlocks > (1 << lengthBits)) throw CryptoError.operationError("AES-CTR counter overflow");
		var ctr = counter.sub(0, 16);
		var out = Bytes.alloc(data.length);
		var batchBlocks = 256;
		var blockIndex = 0;
		while (blockIndex < nBlocks) {
			var count = nBlocks - blockIndex < batchBlocks ? nBlocks - blockIndex : batchBlocks;
			var streamIn = Bytes.alloc(count * 16);
			for (j in 0...count) {
				streamIn.blit(j * 16, ctr, 0, 16);
				incCounterBits(ctr, lengthBits);
			}
			var keystream = aesEcb(key, streamIn);
			var base = blockIndex * 16;
			var end = base + count * 16;
			if (end > data.length) end = data.length;
			for (k in base...end) out.set(k, data.get(k) ^ keystream.get(k - base));
			blockIndex += count;
		}
		return out;
	}

	// Increment the rightmost `bits` (1..128) of 16-byte big-endian block modulo 2^bits.
	static function incCounterBits(ctr:Bytes, bits:Int):Void {
		var fullBytes = bits >> 3;
		var remBits = bits & 7;
		var carry = 1;
		var idx = 15;
		for (_ in 0...fullBytes) {
			var sum = ctr.get(idx) + carry;
			ctr.set(idx, sum & 0xff);
			carry = sum >> 8;
			idx--;
			if (carry == 0) return;
		}
		if (remBits > 0 && carry != 0) {
			var mask = (1 << remBits) - 1;
			var orig = ctr.get(idx);
			var low = ((orig & mask) + carry) & mask;
			ctr.set(idx, (orig & ~mask) | low);
		}
	}

	// ---- AES-GCM (NIST SP 800-38D) over system AES-ECB ----

	static inline function be32(b:Bytes, o:Int):Int
		return (b.get(o) << 24) | (b.get(o + 1) << 16) | (b.get(o + 2) << 8) | b.get(o + 3);

	static inline function putBe32(b:Bytes, o:Int, v:Int):Void {
		b.set(o, (v >>> 24) & 0xff);
		b.set(o + 1, (v >>> 16) & 0xff);
		b.set(o + 2, (v >>> 8) & 0xff);
		b.set(o + 3, v & 0xff);
	}

	static function putBe64Bits(b:Bytes, o:Int, byteLen:Int):Void {
		var bits:Float = (byteLen : Float) * 8.0;
		var hi = Std.int(Math.ffloor(bits / 4294967296.0));
		var lo = Std.int(bits - (hi : Float) * 4294967296.0);
		putBe32(b, o, hi);
		putBe32(b, o + 4, lo);
	}

	// Multiply 16-byte block x by hash subkey h in GF(2^128), writing result into x.
	static function ghashMul(x:Bytes, h0:Int, h1:Int, h2:Int, h3:Int):Void {
		var z0 = 0, z1 = 0, z2 = 0, z3 = 0;
		var v0 = h0, v1 = h1, v2 = h2, v3 = h3;
		for (i in 0...16) {
			var xb = x.get(i);
			var mask = 0x80;
			while (mask != 0) {
				if ((xb & mask) != 0) {
					z0 ^= v0;
					z1 ^= v1;
					z2 ^= v2;
					z3 ^= v3;
				}
				var lsb = v3 & 1;
				v3 = (v3 >>> 1) | ((v2 & 1) << 31);
				v2 = (v2 >>> 1) | ((v1 & 1) << 31);
				v1 = (v1 >>> 1) | ((v0 & 1) << 31);
				v0 = v0 >>> 1;
				if (lsb != 0) v0 ^= 0xe1000000;
				mask >>= 1;
			}
		}
		putBe32(x, 0, z0);
		putBe32(x, 4, z1);
		putBe32(x, 8, z2);
		putBe32(x, 12, z3);
	}

	static function ghashUpdate(state:Bytes, h0:Int, h1:Int, h2:Int, h3:Int, data:Bytes):Void {
		var off = 0;
		while (off < data.length) {
			var n = data.length - off < 16 ? data.length - off : 16;
			for (i in 0...n) state.set(i, state.get(i) ^ data.get(off + i));
			ghashMul(state, h0, h1, h2, h3);
			off += 16;
		}
	}

	static function gcmJ0(iv:Bytes, h0:Int, h1:Int, h2:Int, h3:Int):Bytes {
		var j0 = Bytes.alloc(16);
		if (iv.length == 12) {
			j0.blit(0, iv, 0, 12);
			j0.set(15, 1);
			return j0;
		}
		ghashUpdate(j0, h0, h1, h2, h3, iv);
		var lenBlock = Bytes.alloc(16);
		putBe64Bits(lenBlock, 8, iv.length);
		ghashUpdate(j0, h0, h1, h2, h3, lenBlock);
		return j0;
	}

	static function gcmInc32(b:Bytes):Bytes {
		var out = b.sub(0, 16);
		var c = be32(out, 12) + 1;
		putBe32(out, 12, c);
		return out;
	}

	public static function aesGcmEncrypt(aesEcb:(Bytes, Bytes) -> Bytes, key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		if (iv.length == 0) throw CryptoError.operationError("AES-GCM IV must not be empty");
		var tagBytes = tagBits >> 3;
		var h = aesEcb(key, Bytes.alloc(16));
		var h0 = be32(h, 0), h1 = be32(h, 4), h2 = be32(h, 8), h3 = be32(h, 12);
		var j0 = gcmJ0(iv, h0, h1, h2, h3);
		var ct = data.length == 0 ? Bytes.alloc(0) : aesCtr(aesEcb, key, gcmInc32(j0), 32, data);
		var s = Bytes.alloc(16);
		var aadLen = 0;
		if (aad != null && aad.length > 0) {
			aadLen = aad.length;
			ghashUpdate(s, h0, h1, h2, h3, aad);
		}
		if (ct.length > 0) ghashUpdate(s, h0, h1, h2, h3, ct);
		var lenBlock = Bytes.alloc(16);
		putBe64Bits(lenBlock, 0, aadLen);
		putBe64Bits(lenBlock, 8, ct.length);
		ghashUpdate(s, h0, h1, h2, h3, lenBlock);
		var ej0 = aesEcb(key, j0);
		var out = Bytes.alloc(ct.length + tagBytes);
		if (ct.length > 0) out.blit(0, ct, 0, ct.length);
		for (i in 0...tagBytes) out.set(ct.length + i, s.get(i) ^ ej0.get(i));
		return out;
	}

	public static function aesGcmDecrypt(aesEcb:(Bytes, Bytes) -> Bytes, key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		if (iv.length == 0) throw CryptoError.operationError("AES-GCM IV must not be empty");
		var tagBytes = tagBits >> 3;
		if (data.length < tagBytes) throw CryptoError.operationError("AES-GCM ciphertext too short");
		var ctLen = data.length - tagBytes;
		var ct = ctLen == 0 ? Bytes.alloc(0) : data.sub(0, ctLen);
		var givenTag = data.sub(ctLen, tagBytes);
		var h = aesEcb(key, Bytes.alloc(16));
		var h0 = be32(h, 0), h1 = be32(h, 4), h2 = be32(h, 8), h3 = be32(h, 12);
		var j0 = gcmJ0(iv, h0, h1, h2, h3);
		var s = Bytes.alloc(16);
		var aadLen = 0;
		if (aad != null && aad.length > 0) {
			aadLen = aad.length;
			ghashUpdate(s, h0, h1, h2, h3, aad);
		}
		if (ct.length > 0) ghashUpdate(s, h0, h1, h2, h3, ct);
		var lenBlock = Bytes.alloc(16);
		putBe64Bits(lenBlock, 0, aadLen);
		putBe64Bits(lenBlock, 8, ct.length);
		ghashUpdate(s, h0, h1, h2, h3, lenBlock);
		var ej0 = aesEcb(key, j0);
		var expectedTag = Bytes.alloc(tagBytes);
		for (i in 0...tagBytes) expectedTag.set(i, s.get(i) ^ ej0.get(i));
		if (!constantTimeEquals(givenTag, expectedTag)) throw CryptoError.operationError("AES-GCM authentication tag mismatch");
		return ctLen == 0 ? Bytes.alloc(0) : aesCtr(aesEcb, key, gcmInc32(j0), 32, ct);
	}

	// ---- AES-KW (RFC 3394) over system AES-ECB ----

	public static function aesKwWrap(aesEcbEnc:(Bytes, Bytes) -> Bytes, key:Bytes, data:Bytes):Bytes {
		if (data.length < 16 || data.length % 8 != 0) throw CryptoError.operationError("AES-KW plaintext must be a multiple of 8 bytes (>= 16)");
		var n = data.length >> 3;
		var a = Bytes.ofHex("a6a6a6a6a6a6a6a6");
		var r = data.sub(0, data.length);
		var block = Bytes.alloc(16);
		for (j in 0...6) {
			for (i in 0...n) {
				block.blit(0, a, 0, 8);
				block.blit(8, r, i * 8, 8);
				var b = aesEcbEnc(key, block);
				var t = n * j + i + 1;
				a.blit(0, b, 0, 8);
				a.set(7, a.get(7) ^ (t & 0xff));
				a.set(6, a.get(6) ^ ((t >> 8) & 0xff));
				a.set(5, a.get(5) ^ ((t >> 16) & 0xff));
				a.set(4, a.get(4) ^ ((t >> 24) & 0xff));
				r.blit(i * 8, b, 8, 8);
			}
		}
		var out = Bytes.alloc(8 + data.length);
		out.blit(0, a, 0, 8);
		out.blit(8, r, 0, data.length);
		return out;
	}

	public static function aesKwUnwrap(aesEcbDec:(Bytes, Bytes) -> Bytes, key:Bytes, data:Bytes):Bytes {
		if (data.length < 24 || data.length % 8 != 0) throw CryptoError.operationError("AES-KW ciphertext must be a multiple of 8 bytes (>= 24)");
		var n = (data.length >> 3) - 1;
		var a = data.sub(0, 8);
		var r = data.sub(8, n * 8);
		var block = Bytes.alloc(16);
		var j = 5;
		while (j >= 0) {
			var i = n - 1;
			while (i >= 0) {
				var t = n * j + i + 1;
				block.blit(0, a, 0, 8);
				block.set(7, block.get(7) ^ (t & 0xff));
				block.set(6, block.get(6) ^ ((t >> 8) & 0xff));
				block.set(5, block.get(5) ^ ((t >> 16) & 0xff));
				block.set(4, block.get(4) ^ ((t >> 24) & 0xff));
				block.blit(8, r, i * 8, 8);
				var b = aesEcbDec(key, block);
				a.blit(0, b, 0, 8);
				r.blit(i * 8, b, 8, 8);
				i--;
			}
			j--;
		}
		if (!constantTimeEquals(a, Bytes.ofHex("a6a6a6a6a6a6a6a6"))) throw CryptoError.operationError("AES-KW integrity check failed");
		return r;
	}

	// ---- MGF1 / RSA-PSS (RFC 8017 §9.1) / RSA-OAEP (RFC 8017 §7.1) ----

	public static function mgf1(digest:(String, Bytes) -> Bytes, hash:String, seed:Bytes, maskLen:Int):Bytes {
		var hLen = hashLength(hash);
		var out = Bytes.alloc(maskLen);
		var buf = Bytes.alloc(seed.length + 4);
		buf.blit(0, seed, 0, seed.length);
		var off = 0, counter = 0;
		while (off < maskLen) {
			putBe32(buf, seed.length, counter++);
			var h = digest(hash, buf);
			var take = maskLen - off < hLen ? maskLen - off : hLen;
			out.blit(off, h, 0, take);
			off += take;
		}
		return out;
	}

	public static function emsaPssEncode(digest:(String, Bytes) -> Bytes, hash:String, message:Bytes, emBits:Int, saltLength:Int):Bytes {
		var hLen = hashLength(hash);
		var emLen = (emBits + 7) >> 3;
		if (emLen < hLen + saltLength + 2) throw CryptoError.operationError("RSA-PSS encoding error: saltLength too large");
		var mHash = digest(hash, message);
		var salt = saltLength > 0 ? Entropy.bytes(saltLength) : Bytes.alloc(0);
		var mPrime = Bytes.alloc(8 + hLen + saltLength);
		mPrime.blit(8, mHash, 0, hLen);
		if (saltLength > 0) mPrime.blit(8 + hLen, salt, 0, saltLength);
		var h = digest(hash, mPrime);
		var dbLen = emLen - hLen - 1;
		var db = Bytes.alloc(dbLen);
		db.set(dbLen - saltLength - 1, 1);
		if (saltLength > 0) db.blit(dbLen - saltLength, salt, 0, saltLength);
		var dbMask = mgf1(digest, hash, h, dbLen);
		var em = Bytes.alloc(emLen);
		for (i in 0...dbLen) em.set(i, db.get(i) ^ dbMask.get(i));
		var unusedBits = 8 * emLen - emBits;
		if (unusedBits > 0) em.set(0, em.get(0) & (0xff >> unusedBits));
		em.blit(dbLen, h, 0, hLen);
		em.set(emLen - 1, 0xbc);
		return em;
	}

	public static function emsaPssVerify(digest:(String, Bytes) -> Bytes, hash:String, message:Bytes, em:Bytes, emBits:Int, saltLength:Int):Bool {
		var hLen = hashLength(hash);
		var emLen = (emBits + 7) >> 3;
		if (em.length != emLen || emLen < hLen + saltLength + 2) return false;
		if (em.get(emLen - 1) != 0xbc) return false;
		var unusedBits = 8 * emLen - emBits;
		if (unusedBits > 0 && (em.get(0) & (0xff << (8 - unusedBits))) != 0) return false;
		var dbLen = emLen - hLen - 1;
		var h = em.sub(dbLen, hLen);
		var dbMask = mgf1(digest, hash, h, dbLen);
		var db = Bytes.alloc(dbLen);
		for (i in 0...dbLen) db.set(i, em.get(i) ^ dbMask.get(i));
		if (unusedBits > 0) db.set(0, db.get(0) & (0xff >> unusedBits));
		var psLen = dbLen - saltLength - 1;
		for (i in 0...psLen) if (db.get(i) != 0) return false;
		if (db.get(psLen) != 1) return false;
		var mHash = digest(hash, message);
		var mPrime = Bytes.alloc(8 + hLen + saltLength);
		mPrime.blit(8, mHash, 0, hLen);
		if (saltLength > 0) mPrime.blit(8 + hLen, db, psLen + 1, saltLength);
		return constantTimeEquals(h, digest(hash, mPrime));
	}

	public static function emeOaepEncode(digest:(String, Bytes) -> Bytes, hash:String, message:Bytes, label:Null<Bytes>, k:Int):Bytes {
		var hLen = hashLength(hash);
		if (message.length > k - 2 * hLen - 2) throw CryptoError.operationError("RSA-OAEP message too long");
		var lHash = digest(hash, label ?? Bytes.alloc(0));
		var dbLen = k - hLen - 1;
		var db = Bytes.alloc(dbLen);
		db.blit(0, lHash, 0, hLen);
		db.set(dbLen - message.length - 1, 1);
		if (message.length > 0) db.blit(dbLen - message.length, message, 0, message.length);
		var seed = Entropy.bytes(hLen);
		var dbMask = mgf1(digest, hash, seed, dbLen);
		var maskedDb = Bytes.alloc(dbLen);
		for (i in 0...dbLen) maskedDb.set(i, db.get(i) ^ dbMask.get(i));
		var seedMask = mgf1(digest, hash, maskedDb, hLen);
		var em = Bytes.alloc(k);
		em.set(0, 0);
		for (i in 0...hLen) em.set(1 + i, seed.get(i) ^ seedMask.get(i));
		em.blit(1 + hLen, maskedDb, 0, dbLen);
		return em;
	}

	public static function emeOaepDecode(digest:(String, Bytes) -> Bytes, hash:String, em:Bytes, label:Null<Bytes>, k:Int):Bytes {
		var hLen = hashLength(hash);
		if (em.length != k || k < 2 * hLen + 2) throw CryptoError.operationError("RSA-OAEP decryption failed");
		var lHash = digest(hash, label ?? Bytes.alloc(0));
		var dbLen = k - hLen - 1;
		var maskedSeed = em.sub(1, hLen);
		var maskedDb = em.sub(1 + hLen, dbLen);
		var seedMask = mgf1(digest, hash, maskedDb, hLen);
		var seed = Bytes.alloc(hLen);
		for (i in 0...hLen) seed.set(i, maskedSeed.get(i) ^ seedMask.get(i));
		var dbMask = mgf1(digest, hash, seed, dbLen);
		var db = Bytes.alloc(dbLen);
		for (i in 0...dbLen) db.set(i, maskedDb.get(i) ^ dbMask.get(i));
		var bad = em.get(0);
		for (i in 0...hLen) bad |= db.get(i) ^ lHash.get(i);
		var sepIdx = -1;
		var i = hLen;
		while (i < dbLen) {
			var b = db.get(i);
			if (sepIdx < 0) {
				if (b == 1) sepIdx = i
				else if (b != 0) bad |= 1;
			}
			i++;
		}
		if (bad != 0 || sepIdx < 0) throw CryptoError.operationError("RSA-OAEP decryption failed");
		return db.sub(sepIdx + 1, dbLen - sepIdx - 1);
	}

	// ---- AES-OCB (RFC 7253 OCB3) over AES-ECB ----

	static function ocbDouble(b:Bytes):Bytes {
		var out = Bytes.alloc(16);
		var carry = 0;
		var i = 15;
		while (i >= 0) {
			var v = b.get(i);
			out.set(i, ((v << 1) | carry) & 0xff);
			carry = (v >> 7) & 1;
			i--;
		}
		if (carry != 0) out.set(15, out.get(15) ^ 0x87);
		return out;
	}

	static function ocbNtz(n:Int):Int {
		var c = 0;
		var v = n;
		while ((v & 1) == 0) {
			c++;
			v >>= 1;
		}
		return c;
	}

	static function ocbXor16(a:Bytes, b:Bytes, bOff = 0):Bytes {
		var out = Bytes.alloc(16);
		for (i in 0...16) out.set(i, a.get(i) ^ b.get(bOff + i));
		return out;
	}

	static function ocbGetL(lCache:Array<Bytes>, idx:Int):Bytes {
		while (lCache.length <= idx) lCache.push(ocbDouble(lCache[lCache.length - 1]));
		return lCache[idx];
	}

	static function ocbInit(ecbEnc:(Bytes, Bytes) -> Bytes, key:Bytes, iv:Bytes, tagBits:Int):{
		lStar:Bytes,
		lDollar:Bytes,
		lCache:Array<Bytes>,
		offset0:Bytes
	} {
		if (iv.length < 1 || iv.length > 15) throw CryptoError.operationError("AES-OCB iv must be 1 to 15 bytes");
		if (tagBits != 64 && tagBits != 96 && tagBits != 128) throw CryptoError.operationError('Invalid AES-OCB tagLength: $tagBits');
		var lStar = ecbEnc(key, Bytes.alloc(16));
		var lDollar = ocbDouble(lStar);
		var l0 = ocbDouble(lDollar);
		var nonce = Bytes.alloc(16);
		nonce.set(0, ((tagBits % 128) << 1) & 0xfe);
		var nLen = iv.length;
		nonce.set(15 - nLen, nonce.get(15 - nLen) | 1);
		nonce.blit(16 - nLen, iv, 0, nLen);
		var bottom = nonce.get(15) & 0x3f;
		var top = nonce.sub(0, 16);
		top.set(15, top.get(15) & 0xc0);
		var ktop = ecbEnc(key, top);
		var stretch = Bytes.alloc(24);
		stretch.blit(0, ktop, 0, 16);
		for (i in 0...8) stretch.set(16 + i, ktop.get(i) ^ ktop.get(i + 1));
		var byteOff = bottom >> 3;
		var bitOff = bottom & 7;
		var offset0 = Bytes.alloc(16);
		for (i in 0...16) {
			var b0 = stretch.get(byteOff + i);
			offset0.set(i, bitOff == 0 ? b0 : ((b0 << bitOff) | (stretch.get(byteOff + i + 1) >> (8 - bitOff))) & 0xff);
		}
		return {lStar: lStar, lDollar: lDollar, lCache: [l0], offset0: offset0};
	}

	static function ocbHash(ecbEnc:(Bytes, Bytes) -> Bytes, key:Bytes, aad:Null<Bytes>, lStar:Bytes, lCache:Array<Bytes>):Bytes {
		var sum = Bytes.alloc(16);
		if (aad == null || aad.length == 0) return sum;
		var offset = Bytes.alloc(16);
		var m = aad.length >> 4;
		for (i in 1...m + 1) {
			offset = ocbXor16(offset, ocbGetL(lCache, ocbNtz(i)));
			var enc = ecbEnc(key, ocbXor16(offset, aad, (i - 1) << 4));
			for (j in 0...16) sum.set(j, sum.get(j) ^ enc.get(j));
		}
		var rem = aad.length & 15;
		if (rem > 0) {
			offset = ocbXor16(offset, lStar);
			var block = Bytes.alloc(16);
			block.blit(0, aad, m << 4, rem);
			block.set(rem, 0x80);
			var enc = ecbEnc(key, ocbXor16(block, offset));
			for (j in 0...16) sum.set(j, sum.get(j) ^ enc.get(j));
		}
		return sum;
	}

	public static function aesOcbEncrypt(ecbEnc:(Bytes, Bytes) -> Bytes, key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		var st = ocbInit(ecbEnc, key, iv, tagBits);
		var offset = st.offset0;
		var checksum = Bytes.alloc(16);
		var tagBytes = tagBits >> 3;
		var out = Bytes.alloc(data.length + tagBytes);
		var m = data.length >> 4;
		for (i in 1...m + 1) {
			offset = ocbXor16(offset, ocbGetL(st.lCache, ocbNtz(i)));
			var pOff = (i - 1) << 4;
			var c = ocbXor16(offset, ecbEnc(key, ocbXor16(offset, data, pOff)));
			out.blit(pOff, c, 0, 16);
			for (j in 0...16) checksum.set(j, checksum.get(j) ^ data.get(pOff + j));
		}
		var rem = data.length & 15;
		if (rem > 0) {
			offset = ocbXor16(offset, st.lStar);
			var pad = ecbEnc(key, offset);
			var base = m << 4;
			for (j in 0...rem) {
				var pb = data.get(base + j);
				out.set(base + j, pb ^ pad.get(j));
				checksum.set(j, checksum.get(j) ^ pb);
			}
			checksum.set(rem, checksum.get(rem) ^ 0x80);
		}
		var tagIn = ocbXor16(ocbXor16(checksum, offset), st.lDollar);
		var tagFull = ocbXor16(ecbEnc(key, tagIn), ocbHash(ecbEnc, key, aad, st.lStar, st.lCache));
		out.blit(data.length, tagFull, 0, tagBytes);
		return out;
	}

	public static function aesOcbDecrypt(ecbEnc:(Bytes, Bytes) -> Bytes, ecbDec:(Bytes, Bytes) -> Bytes, key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int,
			data:Bytes):Bytes {
		var st = ocbInit(ecbEnc, key, iv, tagBits);
		var tagBytes = tagBits >> 3;
		if (data.length < tagBytes) throw CryptoError.operationError("AES-OCB ciphertext shorter than tag");
		var cLen = data.length - tagBytes;
		var offset = st.offset0;
		var checksum = Bytes.alloc(16);
		var out = Bytes.alloc(cLen);
		var m = cLen >> 4;
		for (i in 1...m + 1) {
			offset = ocbXor16(offset, ocbGetL(st.lCache, ocbNtz(i)));
			var cOff = (i - 1) << 4;
			var p = ocbXor16(offset, ecbDec(key, ocbXor16(offset, data, cOff)));
			out.blit(cOff, p, 0, 16);
			for (j in 0...16) checksum.set(j, checksum.get(j) ^ p.get(j));
		}
		var rem = cLen & 15;
		if (rem > 0) {
			offset = ocbXor16(offset, st.lStar);
			var pad = ecbEnc(key, offset);
			var base = m << 4;
			for (j in 0...rem) {
				var pb = data.get(base + j) ^ pad.get(j);
				out.set(base + j, pb);
				checksum.set(j, checksum.get(j) ^ pb);
			}
			checksum.set(rem, checksum.get(rem) ^ 0x80);
		}
		var tagIn = ocbXor16(ocbXor16(checksum, offset), st.lDollar);
		var tagFull = ocbXor16(ecbEnc(key, tagIn), ocbHash(ecbEnc, key, aad, st.lStar, st.lCache));
		if (!constantTimeEquals(tagFull.sub(0, tagBytes), data.sub(cLen, tagBytes)))
			throw CryptoError.operationError("AES-OCB authentication tag mismatch");
		return out;
	}

	// ---- Strict PKCS#7 AES-CBC Decrypt ----

	public static function aesCbcDecrypt(ecbDec:(Bytes, Bytes) -> Bytes, key:Bytes, iv:Bytes, data:Bytes):Bytes {
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC iv must be 16 bytes");
		if (data.length == 0 || (data.length & 15) != 0) throw CryptoError.operationError("AES-CBC ciphertext must be a non-empty multiple of 16 bytes");
		var raw = ecbDec(key, data);
		var n = data.length;
		var out = Bytes.alloc(n);
		for (i in 0...16) out.set(i, raw.get(i) ^ iv.get(i));
		var pos = 16;
		while (pos < n) {
			for (i in 0...16) out.set(pos + i, raw.get(pos + i) ^ data.get(pos - 16 + i));
			pos += 16;
		}
		var pad = out.get(n - 1);
		var bad = (pad < 1 || pad > 16) ? 1 : 0;
		var checkLen = bad == 0 ? pad : 16;
		for (i in 0...checkLen) {
			if (out.get(n - 1 - i) != pad) bad = 1;
		}
		if (bad != 0) throw CryptoError.operationError("Invalid AES-CBC PKCS#7 padding");
		return out.sub(0, n - pad);
	}
}

@:structInit
private class EcCurve {
	public var p:haxe.ds.Vector<Int>;
	public var b:haxe.ds.Vector<Int>;
	public var n:haxe.ds.Vector<Int>;
	public var gx:haxe.ds.Vector<Int>;
	public var gy:haxe.ds.Vector<Int>;
	public var sqrtExp:haxe.ds.Vector<Int>;
	public var coord:Int;
}

@:structInit class RsaPublicInfo {
	public var modulusLength:Int;
	public var publicExponent:Bytes;
	public var n:Bytes;
	public var e:Bytes;
}

@:structInit class RsaPrivateInfo {
	public var modulusLength:Int;
	public var publicExponent:Bytes;
	public var n:Bytes;
	public var e:Bytes;
	public var d:Bytes;
	public var p:Bytes;
	public var q:Bytes;
	public var dp:Bytes;
	public var dq:Bytes;
	public var qi:Bytes;
}
