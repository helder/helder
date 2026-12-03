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
	public static inline var OID_ED25519 = "1.3.101.112";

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

	public static function rsaPublicInfo(pkcs1:Bytes):{modulusLength:Int, publicExponent:Bytes, n:Bytes, e:Bytes} {
		var root = derRead(pkcs1, 0);
		if (root.tag != 0x30 || root.end != pkcs1.length) throw CryptoError.dataError("Invalid RSAPublicKey DER");
		var parts = derChildren(pkcs1, root);
		if (parts.length != 2) throw CryptoError.dataError("Invalid RSAPublicKey fields");
		var n = readUnsignedInt(pkcs1, parts[0]);
		var e = readUnsignedInt(pkcs1, parts[1]);
		return {modulusLength: bitLength(n), publicExponent: e, n: n, e: e};
	}

	public static function rsaPrivateInfo(pkcs1:Bytes):{modulusLength:Int, publicExponent:Bytes, n:Bytes, e:Bytes, d:Bytes, p:Bytes, q:Bytes, dp:Bytes, dq:Bytes, qi:Bytes} {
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

	public static function ecPublicToSpki(curve:String, x963Pub:Bytes):Bytes {
		var coord = curveCoordBytes(curve);
		if (x963Pub.length != 1 + 2 * coord || x963Pub.get(0) != 4) throw CryptoError.dataError("Invalid EC public key");
		return Der.seq([Der.seq([Der.oid(OID_EC_PUBLIC), Der.oid(curveOid(curve))]), Der.bitString(x963Pub)]);
	}

	public static function ecSpkiToPublic(curve:String, spki:Bytes):Bytes {
		var coord = curveCoordBytes(curve);
		var root = derRead(spki, 0);
		if (root.tag != 0x30 || root.end != spki.length) throw CryptoError.dataError("Invalid EC SPKI");
		var parts = derChildren(spki, root);
		if (parts.length != 2 || parts[0].tag != 0x30) throw CryptoError.dataError("Invalid EC SPKI structure");
		var algParts = derChildren(spki, parts[0]);
		if (algParts.length != 2 || readOid(spki, algParts[0]) != OID_EC_PUBLIC || readOid(spki, algParts[1]) != curveOid(curve))
			throw CryptoError.dataError("EC SPKI curve mismatch");
		var raw = readBitString(spki, parts[1]);
		if (raw.length != 1 + 2 * coord || raw.get(0) != 4) throw CryptoError.dataError("Unsupported EC point format");
		return raw;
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
				if (inner.length == 1) pub = readBitString(ecBytes, inner[0]);
			}
		}
		if (pub == null || pub.length != 1 + 2 * coord || pub.get(0) != 4)
			throw CryptoError.dataError("EC PKCS#8 private key must include uncompressed publicKey");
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

	// ---- Ed25519 key formats (RFC 8410) ----

	public static function ed25519PublicToSpki(raw:Bytes):Bytes {
		if (raw.length != 32) throw CryptoError.dataError("Invalid Ed25519 public key length");
		return Der.seq([Der.seq([Der.oid(OID_ED25519)]), Der.bitString(raw)]);
	}

	public static function ed25519SpkiToPublic(spki:Bytes):Bytes {
		var root = derRead(spki, 0);
		var parts = derChildren(spki, root);
		if (root.tag != 0x30 || parts.length != 2 || parts[0].tag != 0x30) throw CryptoError.dataError("Invalid Ed25519 SPKI");
		var algParts = derChildren(spki, parts[0]);
		if (algParts.length != 1 || readOid(spki, algParts[0]) != OID_ED25519) throw CryptoError.dataError("SPKI is not Ed25519");
		var raw = readBitString(spki, parts[1]);
		if (raw.length != 32) throw CryptoError.dataError("Invalid Ed25519 public key length");
		return raw;
	}

	public static function ed25519PrivateToPkcs8(raw:Bytes):Bytes {
		if (raw.length != 32) throw CryptoError.dataError("Invalid Ed25519 private key length");
		return Der.seq([Der.small(0), Der.seq([Der.oid(OID_ED25519)]), octetString(octetString(raw))]);
	}

	public static function ed25519Pkcs8ToPrivate(pkcs8:Bytes):Bytes {
		var root = derRead(pkcs8, 0);
		var parts = derChildren(pkcs8, root);
		if (root.tag != 0x30 || parts.length < 3 || parts[1].tag != 0x30 || parts[2].tag != 0x04) throw CryptoError.dataError("Invalid Ed25519 PKCS#8");
		var algParts = derChildren(pkcs8, parts[1]);
		if (algParts.length != 1 || readOid(pkcs8, algParts[0]) != OID_ED25519) throw CryptoError.dataError("PKCS#8 is not Ed25519");
		var innerBytes = pkcs8.sub(parts[2].start, parts[2].end - parts[2].start);
		var inner = derRead(innerBytes, 0);
		if (inner.tag != 0x04) throw CryptoError.dataError("Invalid Ed25519 private key octet string");
		var raw = innerBytes.sub(inner.start, inner.end - inner.start);
		if (raw.length != 32) throw CryptoError.dataError("Invalid Ed25519 private key length");
		return raw;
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
			case _: "";
		}

	public static function octToJwk(raw:Bytes, algo:String, hash:Null<String>, ext:Bool, ops:Array<String>):Dynamic
		return {
			kty: "oct",
			k: b64UrlEncode(raw),
			alg: jwkSymmetricAlg(algo, hash, raw.length * 8),
			ext: ext,
			key_ops: ops.copy()
		};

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
}
