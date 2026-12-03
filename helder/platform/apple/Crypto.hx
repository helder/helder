package helder.platform.apple;

import haxe.io.Bytes;
import helder.web.crypto.CryptoBackend;
import helder.web.crypto.CryptoError;
import helder.web.crypto.KeyFormat;
import hxmc.unsafe.*;

// Apple WebCrypto backend over CommonCrypto (libSystem) and Security.framework
// (SecKey). Covers SHA-1/256/384/512, HMAC, AES-CBC/CTR/GCM/KW, PBKDF2, HKDF,
// RSASSA-PKCS1-v1_5, RSA-PSS, RSA-OAEP, ECDSA (P-256/P-384/P-521), and ECDH.
// Ed25519 is not exposed by SecKey and throws NotSupportedError.
@:hxmc.unsafe(gc)
class Crypto extends BaseCryptoBackend {
	static var syms = new Map<String, Ptr>();
	static var rawSyms = new Map<String, Ptr>();

	public function new() {
		super();
	}

	override public function available():Bool
		return true;

	static function secConst(name:String):Ptr {
		var p = syms.get(name);
		if (p != null) return p;
		var slot = Arena.scopedValue(a -> Posix.dlsym(Ptr.ofI64(-2), a.cstring(name)));
		if (slot.isNull()) throw CryptoError.notSupported('Apple Security symbol missing: $name');
		var val = Mem.getPtr(slot, 0);
		if (val.isNull()) throw CryptoError.notSupported('Apple Security symbol null: $name');
		syms.set(name, val);
		return val;
	}

	static function cfStruct(name:String):Ptr {
		var p = rawSyms.get(name);
		if (p != null) return p;
		var val = Arena.scopedValue(a -> Posix.dlsym(Ptr.ofI64(-2), a.cstring(name)));
		if (val.isNull()) throw CryptoError.notSupported('CoreFoundation symbol missing: $name');
		rawSyms.set(name, val);
		return val;
	}

	static function copyBytes(a:Arena, b:Bytes):Ptr {
		var p = a.alloc(b.length > 0 ? b.length : 1, 1);
		if (b.length > 0) LibC.memcpy(p, BytesPtr.of(b, 0, b.length), (b.length : hxmc.I64));
		return p;
	}

	static function cfDataFromBytes(b:Bytes):Ptr
		return Arena.scopedValue(a -> {
			var p = copyBytes(a, b);
			var cf = CF.CFDataCreate(Ptr.nil(), p, (b.length : hxmc.I64));
			if (cf.isNull()) throw CryptoError.operationError("CFDataCreate failed");
			cf;
		});

	static function bytesFromCfData(cf:Ptr):Bytes {
		var n = CF.CFDataGetLength(cf).toInt();
		var out = Bytes.alloc(n);
		if (n > 0) {
			var p = CF.CFDataGetBytePtr(cf);
			if (!p.isNull()) BytesPtr.copyIn(out, 0, p, n);
		}
		return out;
	}

	static function cfNumberI32(v:Int):Ptr
		return Arena.scopedValue(a -> {
			var p:Ptr<Int32> = a.alloc(4, 4);
			p.value = v;
			var n = CF.CFNumberCreate(Ptr.nil(), 3, cast p); // kCFNumberSInt32Type = 3
			if (n.isNull()) throw CryptoError.operationError("CFNumberCreate failed");
			n;
		});

	static function cfDict(keys:Array<Ptr>, vals:Array<Ptr>):Ptr
		return Arena.scopedValue(a -> {
			var n = keys.length;
			var ks = a.alloc(n > 0 ? n * 8 : 8, 8);
			var vs = a.alloc(n > 0 ? n * 8 : 8, 8);
			for (i in 0...n) {
				Mem.setPtr(ks, i * 8, keys[i]);
				Mem.setPtr(vs, i * 8, vals[i]);
			}
			var dict = CF.CFDictionaryCreate(Ptr.nil(), ks, vs, (n : hxmc.I64), cfStruct("kCFTypeDictionaryKeyCallBacks"),
				cfStruct("kCFTypeDictionaryValueCallBacks"));
			if (dict.isNull()) throw CryptoError.operationError("CFDictionaryCreate failed");
			dict;
		});

	static function releaseErr(errSlot:Ptr):Void {
		var e = Mem.getPtr(errSlot, 0);
		if (!e.isNull()) CF.CFRelease(e);
	}

	// ---- Digest ----

	override public function digest(hash:String, data:Bytes):Bytes {
		var len = KeyFormat.hashLength(hash);
		var out = Bytes.alloc(len);
		Arena.scoped(a -> {
			var inP = copyBytes(a, data);
			var md = a.alloc(len, 1);
			switch hash {
				case "SHA-1": CC.CC_SHA1(inP, data.length, md);
				case "SHA-256": CC.CC_SHA256(inP, data.length, md);
				case "SHA-384": CC.CC_SHA384(inP, data.length, md);
				case "SHA-512": CC.CC_SHA512(inP, data.length, md);
				case _: throw CryptoError.notSupported('Unsupported digest algorithm: $hash');
			}
			BytesPtr.copyIn(out, 0, md, len);
		});
		return out;
	}

	// ---- HMAC ----

	static function hmacAlg(hash:String):Int
		return switch hash {
			case "SHA-1": 0; // kCCHmacAlgSHA1
			case "SHA-256": 2; // kCCHmacAlgSHA256
			case "SHA-384": 3; // kCCHmacAlgSHA384
			case "SHA-512": 4; // kCCHmacAlgSHA512
			case _: throw CryptoError.notSupported('Unsupported HMAC hash: $hash');
		}

	override public function hmacSign(hash:String, key:Bytes, data:Bytes):Bytes {
		var alg = hmacAlg(hash);
		var len = KeyFormat.hashLength(hash);
		var out = Bytes.alloc(len);
		Arena.scoped(a -> {
			var kP = copyBytes(a, key);
			var dP = copyBytes(a, data);
			var mac = a.alloc(len, 1);
			CC.CCHmac(alg, kP, (key.length : hxmc.I64), dP, (data.length : hxmc.I64), mac);
			BytesPtr.copyIn(out, 0, mac, len);
		});
		return out;
	}

	// ---- AES (CommonCrypto) ----

	static function checkAesKey(key:Bytes):Void {
		if (key.length != 16 && key.length != 24 && key.length != 32)
			throw CryptoError.dataError('Invalid AES key length: ${key.length * 8} bits');
	}

	override function aesEcbEncrypt(key:Bytes, data:Bytes):Bytes {
		checkAesKey(key);
		if (data.length % 16 != 0) throw CryptoError.operationError("AES-ECB input must be a multiple of 16 bytes");
		if (data.length == 0) return Bytes.alloc(0);
		return ccCrypt(0, 2, key, null, data); // kCCEncrypt=0, kCCOptionECBMode=2
	}

	override function aesEcbDecrypt(key:Bytes, data:Bytes):Bytes {
		checkAesKey(key);
		if (data.length % 16 != 0) throw CryptoError.operationError("AES-ECB input must be a multiple of 16 bytes");
		if (data.length == 0) return Bytes.alloc(0);
		return ccCrypt(1, 2, key, null, data); // kCCDecrypt=1, kCCOptionECBMode=2
	}

	override public function aesCbcEncrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		checkAesKey(key);
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC IV must be 16 bytes");
		return ccCrypt(0, 1, key, iv, data); // kCCEncrypt=0, kCCOptionPKCS7Padding=1
	}

	override public function aesCbcDecrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		checkAesKey(key);
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC IV must be 16 bytes");
		if (data.length == 0 || data.length % 16 != 0) throw CryptoError.operationError("AES-CBC ciphertext must be a non-empty multiple of 16 bytes");
		return ccCrypt(1, 1, key, iv, data); // kCCDecrypt=1, kCCOptionPKCS7Padding=1
	}

	static function ccCrypt(op:Int, options:Int, key:Bytes, iv:Null<Bytes>, data:Bytes):Bytes {
		var outCap = data.length + 16;
		return Arena.scopedValue(a -> {
			var kP = copyBytes(a, key);
			var ivP = iv != null ? copyBytes(a, iv) : Ptr.nil();
			var inP = copyBytes(a, data);
			var outP = a.alloc(outCap, 16);
			var moved = a.alloc(8, 8);
			Mem.setI64(moved, 0, 0);
			var status = CC.CCCrypt(op, 0, options, kP, (key.length : hxmc.I64), ivP, inP, (data.length : hxmc.I64), outP, (outCap : hxmc.I64), moved);
			if (status != 0) throw CryptoError.operationError('AES operation failed (CCCrypt status $status)');
			var n = Mem.getI64(moved, 0).toInt();
			var res = Bytes.alloc(n);
			if (n > 0) BytesPtr.copyIn(res, 0, outP, n);
			res;
		});
	}

	// ---- PBKDF2 ----

	static function pbkdf2Prf(hash:String):Int
		return switch hash {
			case "SHA-1": 1; // kCCPRFHmacAlgSHA1
			case "SHA-256": 3; // kCCPRFHmacAlgSHA256
			case "SHA-384": 4; // kCCPRFHmacAlgSHA384
			case "SHA-512": 5; // kCCPRFHmacAlgSHA512
			case _: throw CryptoError.notSupported('Unsupported PBKDF2 hash: $hash');
		}

	override public function pbkdf2(hash:String, password:Bytes, salt:Bytes, iterations:Int, lengthBytes:Int):Bytes {
		if (iterations < 1) throw CryptoError.operationError("PBKDF2 iterations must be positive");
		if (lengthBytes == 0) return Bytes.alloc(0);
		var prf = pbkdf2Prf(hash);
		var out = Bytes.alloc(lengthBytes);
		Arena.scoped(a -> {
			var pP = copyBytes(a, password);
			var sP = copyBytes(a, salt);
			var dP = a.alloc(lengthBytes, 1);
			var status = CC.CCKeyDerivationPBKDF(2, pP, (password.length : hxmc.I64), sP, (salt.length : hxmc.I64), prf, iterations, dP,
				(lengthBytes : hxmc.I64));
			if (status != 0) throw CryptoError.operationError('PBKDF2 failed (status $status)');
			BytesPtr.copyIn(out, 0, dP, lengthBytes);
		});
		return out;
	}

	// ---- SecKey helpers ----

	static function importSecKey(keyType:Ptr, keyClass:Ptr, bits:Int, raw:Bytes):Ptr {
		var cfData = cfDataFromBytes(raw);
		var cfBits = cfNumberI32(bits);
		var attrs = cfDict([secConst("kSecAttrKeyType"), secConst("kSecAttrKeyClass"), secConst("kSecAttrKeySizeInBits")], [keyType, keyClass, cfBits]);
		var key = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var k = Sec.SecKeyCreateWithData(cfData, attrs, err);
			releaseErr(err);
			k;
		});
		CF.CFRelease(attrs);
		CF.CFRelease(cfBits);
		CF.CFRelease(cfData);
		if (key.isNull()) throw CryptoError.dataError("Failed to import key with Security.framework");
		return key;
	}

	static function exportSecKey(key:Ptr):Bytes {
		var cfData = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var d = Sec.SecKeyCopyExternalRepresentation(key, err);
			releaseErr(err);
			d;
		});
		if (cfData.isNull()) throw CryptoError.operationError("SecKeyCopyExternalRepresentation failed");
		var bytes = bytesFromCfData(cfData);
		CF.CFRelease(cfData);
		return bytes;
	}

	static function generateSecKeyPair(keyType:Ptr, bits:Int):RawKeyPair {
		var cfBits = cfNumberI32(bits);
		var params = cfDict([secConst("kSecAttrKeyType"), secConst("kSecAttrKeySizeInBits")], [keyType, cfBits]);
		var priv = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var k = Sec.SecKeyCreateRandomKey(params, err);
			releaseErr(err);
			k;
		});
		CF.CFRelease(params);
		CF.CFRelease(cfBits);
		if (priv.isNull()) throw CryptoError.operationError("SecKeyCreateRandomKey failed");
		var pub = Sec.SecKeyCopyPublicKey(priv);
		if (pub.isNull()) {
			CF.CFRelease(priv);
			throw CryptoError.operationError("SecKeyCopyPublicKey failed");
		}
		var privBytes = try exportSecKey(priv) catch (e:Dynamic) {
			CF.CFRelease(pub);
			CF.CFRelease(priv);
			throw e;
		};
		var pubBytes = try exportSecKey(pub) catch (e:Dynamic) {
			CF.CFRelease(pub);
			CF.CFRelease(priv);
			throw e;
		};
		CF.CFRelease(pub);
		CF.CFRelease(priv);
		return {publicKey: pubBytes, privateKey: privBytes};
	}

	static function secSign(key:Ptr, alg:Ptr, data:Bytes):Bytes {
		var cfData = cfDataFromBytes(data);
		var cfSig = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var s = Sec.SecKeyCreateSignature(key, alg, cfData, err);
			releaseErr(err);
			s;
		});
		CF.CFRelease(cfData);
		if (cfSig.isNull()) throw CryptoError.operationError("SecKeyCreateSignature failed");
		var sig = bytesFromCfData(cfSig);
		CF.CFRelease(cfSig);
		return sig;
	}

	static function secVerify(key:Ptr, alg:Ptr, data:Bytes, signature:Bytes):Bool {
		var cfData = cfDataFromBytes(data);
		var cfSig = cfDataFromBytes(signature);
		var ok = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var r = Sec.SecKeyVerifySignature(key, alg, cfData, cfSig, err);
			releaseErr(err);
			r != 0;
		});
		CF.CFRelease(cfSig);
		CF.CFRelease(cfData);
		return ok;
	}

	static function secEncrypt(key:Ptr, alg:Ptr, data:Bytes):Bytes {
		var cfData = cfDataFromBytes(data);
		var cfOut = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var r = Sec.SecKeyCreateEncryptedData(key, alg, cfData, err);
			releaseErr(err);
			r;
		});
		CF.CFRelease(cfData);
		if (cfOut.isNull()) throw CryptoError.operationError("SecKeyCreateEncryptedData failed");
		var out = bytesFromCfData(cfOut);
		CF.CFRelease(cfOut);
		return out;
	}

	static function secDecrypt(key:Ptr, alg:Ptr, data:Bytes):Bytes {
		var cfData = cfDataFromBytes(data);
		var cfOut = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var r = Sec.SecKeyCreateDecryptedData(key, alg, cfData, err);
			releaseErr(err);
			r;
		});
		CF.CFRelease(cfData);
		if (cfOut.isNull()) throw CryptoError.operationError("SecKeyCreateDecryptedData failed");
		var out = bytesFromCfData(cfOut);
		CF.CFRelease(cfOut);
		return out;
	}

	// ---- RSA ----

	static function hashSuffix(hash:String):String
		return switch hash {
			case "SHA-1": "SHA1";
			case "SHA-256": "SHA256";
			case "SHA-384": "SHA384";
			case "SHA-512": "SHA512";
			case _: throw CryptoError.notSupported('Unsupported hash: $hash');
		}

	override public function rsaGenerate(modulusBits:Int, publicExponent:Bytes):RawKeyPair {
		if (modulusBits < 256 || modulusBits % 8 != 0) throw CryptoError.operationError('Invalid RSA modulusLength: $modulusBits');
		var s = 0;
		while (s < publicExponent.length && publicExponent.get(s) == 0) s++;
		var eLen = publicExponent.length - s;
		if (eLen != 3 || publicExponent.get(s) != 1 || publicExponent.get(s + 1) != 0 || publicExponent.get(s + 2) != 1)
			throw CryptoError.notSupported("Apple Security.framework only supports RSA publicExponent 65537");
		return generateSecKeyPair(secConst("kSecAttrKeyTypeRSA"), modulusBits);
	}

	override public function rsaSignPkcs1(hash:String, privatePkcs1:Bytes, data:Bytes):Bytes {
		var info = KeyFormat.rsaPrivateInfo(privatePkcs1);
		var key = importSecKey(secConst("kSecAttrKeyTypeRSA"), secConst("kSecAttrKeyClassPrivate"), info.modulusLength, privatePkcs1);
		var res = try secSign(key, secConst("kSecKeyAlgorithmRSASignatureMessagePKCS1v15" + hashSuffix(hash)), data) catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function rsaVerifyPkcs1(hash:String, publicPkcs1:Bytes, signature:Bytes, data:Bytes):Bool {
		var info = KeyFormat.rsaPublicInfo(publicPkcs1);
		var key = importSecKey(secConst("kSecAttrKeyTypeRSA"), secConst("kSecAttrKeyClassPublic"), info.modulusLength, publicPkcs1);
		var res = try secVerify(key, secConst("kSecKeyAlgorithmRSASignatureMessagePKCS1v15" + hashSuffix(hash)), data, signature) catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function rsaSignPss(hash:String, privatePkcs1:Bytes, saltLength:Int, data:Bytes):Bytes {
		var info = KeyFormat.rsaPrivateInfo(privatePkcs1);
		var key = importSecKey(secConst("kSecAttrKeyTypeRSA"), secConst("kSecAttrKeyClassPrivate"), info.modulusLength, privatePkcs1);
		var hLen = KeyFormat.hashLength(hash);
		var res = try {
			if (saltLength == hLen) secSign(key, secConst("kSecKeyAlgorithmRSASignatureMessagePSS" + hashSuffix(hash)), data)
			else {
				var em = KeyFormat.emsaPssEncode(digest, hash, data, info.modulusLength - 1, saltLength);
				secSign(key, secConst("kSecKeyAlgorithmRSASignatureRaw"), em);
			}
		} catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function rsaVerifyPss(hash:String, publicPkcs1:Bytes, saltLength:Int, signature:Bytes, data:Bytes):Bool {
		var info = KeyFormat.rsaPublicInfo(publicPkcs1);
		var key = importSecKey(secConst("kSecAttrKeyTypeRSA"), secConst("kSecAttrKeyClassPublic"), info.modulusLength, publicPkcs1);
		var hLen = KeyFormat.hashLength(hash);
		var res = try {
			if (saltLength == hLen) secVerify(key, secConst("kSecKeyAlgorithmRSASignatureMessagePSS" + hashSuffix(hash)), data, signature)
			else {
				var k = (info.modulusLength + 7) >> 3;
				if (signature.length != k) false
				else {
					var em = try secEncrypt(key, secConst("kSecKeyAlgorithmRSAEncryptionRaw"), signature) catch (_:Dynamic) null;
					em != null && KeyFormat.emsaPssVerify(digest, hash, data, em, info.modulusLength - 1, saltLength);
				}
			}
		} catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function rsaEncryptOaep(hash:String, publicPkcs1:Bytes, label:Null<Bytes>, data:Bytes):Bytes {
		var info = KeyFormat.rsaPublicInfo(publicPkcs1);
		var key = importSecKey(secConst("kSecAttrKeyTypeRSA"), secConst("kSecAttrKeyClassPublic"), info.modulusLength, publicPkcs1);
		var res = try {
			if (label == null || label.length == 0) secEncrypt(key, secConst("kSecKeyAlgorithmRSAEncryptionOAEP" + hashSuffix(hash)), data)
			else {
				var k = (info.modulusLength + 7) >> 3;
				var em = KeyFormat.emeOaepEncode(digest, hash, data, label, k);
				secEncrypt(key, secConst("kSecKeyAlgorithmRSAEncryptionRaw"), em);
			}
		} catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function rsaDecryptOaep(hash:String, privatePkcs1:Bytes, label:Null<Bytes>, data:Bytes):Bytes {
		var info = KeyFormat.rsaPrivateInfo(privatePkcs1);
		var key = importSecKey(secConst("kSecAttrKeyTypeRSA"), secConst("kSecAttrKeyClassPrivate"), info.modulusLength, privatePkcs1);
		var res = try {
			if (label == null || label.length == 0) secDecrypt(key, secConst("kSecKeyAlgorithmRSAEncryptionOAEP" + hashSuffix(hash)), data)
			else {
				var k = (info.modulusLength + 7) >> 3;
				var em = secDecrypt(key, secConst("kSecKeyAlgorithmRSAEncryptionRaw"), data);
				KeyFormat.emeOaepDecode(digest, hash, em, label, k);
			}
		} catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	// ---- ECDSA & ECDH ----

	override public function ecGenerate(curve:String):RawKeyPair {
		var bits = KeyFormat.curveBits(curve);
		return generateSecKeyPair(secConst("kSecAttrKeyTypeECSECPrimeRandom"), bits);
	}

	override public function ecSign(curve:String, hash:String, privateX963:Bytes, data:Bytes):Bytes {
		var bits = KeyFormat.curveBits(curve);
		var key = importSecKey(secConst("kSecAttrKeyTypeECSECPrimeRandom"), secConst("kSecAttrKeyClassPrivate"), bits, privateX963);
		var res = try secSign(key, secConst("kSecKeyAlgorithmECDSASignatureMessageRFC4754" + hashSuffix(hash)), data) catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function ecVerify(curve:String, hash:String, publicX963:Bytes, signature:Bytes, data:Bytes):Bool {
		var bits = KeyFormat.curveBits(curve);
		var coord = KeyFormat.curveCoordBytes(curve);
		if (signature.length != 2 * coord) return false;
		var key = importSecKey(secConst("kSecAttrKeyTypeECSECPrimeRandom"), secConst("kSecAttrKeyClassPublic"), bits, publicX963);
		var res = try secVerify(key, secConst("kSecKeyAlgorithmECDSASignatureMessageRFC4754" + hashSuffix(hash)), data, signature) catch (e:Dynamic) {
			CF.CFRelease(key);
			throw e;
		};
		CF.CFRelease(key);
		return res;
	}

	override public function ecdhDerive(curve:String, privateX963:Bytes, publicX963:Bytes):Bytes {
		var bits = KeyFormat.curveBits(curve);
		var privKey = importSecKey(secConst("kSecAttrKeyTypeECSECPrimeRandom"), secConst("kSecAttrKeyClassPrivate"), bits, privateX963);
		var pubKey = try importSecKey(secConst("kSecAttrKeyTypeECSECPrimeRandom"), secConst("kSecAttrKeyClassPublic"), bits, publicX963) catch (e:Dynamic) {
			CF.CFRelease(privKey);
			throw e;
		};
		var params = cfDict([], []);
		var cfOut = Arena.scopedValue(a -> {
			var err = a.alloc(8, 8);
			Mem.setPtr(err, 0, Ptr.nil());
			var r = Sec.SecKeyCopyKeyExchangeResult(privKey, secConst("kSecKeyAlgorithmECDHKeyExchangeStandard"), pubKey, params, err);
			releaseErr(err);
			r;
		});
		CF.CFRelease(params);
		CF.CFRelease(pubKey);
		CF.CFRelease(privKey);
		if (cfOut.isNull()) throw CryptoError.operationError("ECDH key exchange failed");
		var out = bytesFromCfData(cfOut);
		CF.CFRelease(cfOut);
		return out;
	}
}

@:hxmc.c
private extern class CC {
	static function CC_SHA1(data:Ptr, len:Int, md:Ptr):Ptr;
	static function CC_SHA256(data:Ptr, len:Int, md:Ptr):Ptr;
	static function CC_SHA384(data:Ptr, len:Int, md:Ptr):Ptr;
	static function CC_SHA512(data:Ptr, len:Int, md:Ptr):Ptr;
	static function CCHmac(algorithm:Int, key:Ptr, keyLength:hxmc.I64, data:Ptr, dataLength:hxmc.I64, macOut:Ptr):Void;
	static function CCCrypt(op:Int, alg:Int, options:Int, key:Ptr, keyLength:hxmc.I64, iv:Ptr, dataIn:Ptr, dataInLength:hxmc.I64, dataOut:Ptr,
		dataOutAvailable:hxmc.I64, dataOutMoved:Ptr):Int;
	static function CCKeyDerivationPBKDF(algorithm:Int, password:Ptr, passwordLen:hxmc.I64, salt:Ptr, saltLen:hxmc.I64, prf:Int, rounds:Int,
		derivedKey:Ptr, derivedKeyLen:hxmc.I64):Int;
}

@:hxmc.c @:hxmc.framework("CoreFoundation")
private extern class CF {
	static function CFRelease(cf:Ptr):Void;
	static function CFDataCreate(alloc:Ptr, bytes:Ptr, length:hxmc.I64):Ptr;
	static function CFDataGetLength(data:Ptr):hxmc.I64;
	static function CFDataGetBytePtr(data:Ptr):Ptr;
	static function CFNumberCreate(alloc:Ptr, type:hxmc.I64, valuePtr:Ptr):Ptr;
	static function CFDictionaryCreate(alloc:Ptr, keys:Ptr, values:Ptr, numValues:hxmc.I64, keyCb:Ptr, valCb:Ptr):Ptr;
}

@:hxmc.c @:hxmc.framework("Security")
private extern class Sec {
	static function SecKeyCreateRandomKey(params:Ptr, err:Ptr):Ptr;
	static function SecKeyCreateWithData(data:Ptr, attrs:Ptr, err:Ptr):Ptr;
	static function SecKeyCopyPublicKey(key:Ptr):Ptr;
	static function SecKeyCopyExternalRepresentation(key:Ptr, err:Ptr):Ptr;
	static function SecKeyCreateSignature(key:Ptr, alg:Ptr, data:Ptr, err:Ptr):Ptr;
	static function SecKeyVerifySignature(key:Ptr, alg:Ptr, data:Ptr, sig:Ptr, err:Ptr):UInt8;
	static function SecKeyCreateEncryptedData(key:Ptr, alg:Ptr, data:Ptr, err:Ptr):Ptr;
	static function SecKeyCreateDecryptedData(key:Ptr, alg:Ptr, data:Ptr, err:Ptr):Ptr;
	static function SecKeyCopyKeyExchangeResult(priv:Ptr, alg:Ptr, pub:Ptr, params:Ptr, err:Ptr):Ptr;
}
