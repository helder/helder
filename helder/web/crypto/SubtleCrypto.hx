package helder.web.crypto;

import haxe.Json;
import haxe.io.Bytes;
import helder.web.crypto.CryptoBackend.CryptoBackends;
import helder.web.crypto.CryptoKey;

// W3C Web Cryptography API's SubtleCrypto, backed by the platform's system
// crypto library (helder.web.crypto.CryptoBackends.current()). Methods throw
// CryptoError (with standard DOMException names, including NotSupportedError
// where the system backend lacks an algorithm). Script bindings (WebBind)
// expose every method as returning a Promise and ArrayBuffers where required.
@:typescript
class SubtleCrypto {
	@:noCompletion public static final instance:SubtleCrypto = new SubtleCrypto();

	// (its script object, once made: WebBind)
	@:noCompletion public var script:Dynamic = null;

	@:noCompletion final backend:CryptoBackend;

	@:noCompletion public function new(?backend:CryptoBackend) {
		this.backend = backend ?? CryptoBackends.current();
	}

	// ---- Digest ----

	@:webbind.promise @:webbind.arrayBuffer
	public function digest(algorithm:Dynamic, data:Bytes):Bytes {
		var hash = normalizeHash(algorithm);
		return backend.digest(hash, data);
	}

	// ---- Encrypt / Decrypt ----

	@:webbind.promise @:webbind.arrayBuffer
	public function encrypt(algorithm:Dynamic, key:CryptoKey, data:Bytes):Bytes {
		var name = normalizeAlgoName(algorithm);
		if (!key.hasUsage("encrypt")) throw CryptoError.invalidAccess("Key does not allow 'encrypt'");
		if (key.algoName != name) throw CryptoError.invalidAccess('Key algorithm "${key.algoName}" does not match "$name"');
		return encryptRaw(name, algorithm, key, data);
	}

	@:webbind.promise @:webbind.arrayBuffer
	public function decrypt(algorithm:Dynamic, key:CryptoKey, data:Bytes):Bytes {
		var name = normalizeAlgoName(algorithm);
		if (!key.hasUsage("decrypt")) throw CryptoError.invalidAccess("Key does not allow 'decrypt'");
		if (key.algoName != name) throw CryptoError.invalidAccess('Key algorithm "${key.algoName}" does not match "$name"');
		return decryptRaw(name, algorithm, key, data);
	}

	function encryptRaw(name:String, algorithm:Dynamic, key:CryptoKey, data:Bytes):Bytes {
		var raw = requireRaw(key);
		return switch name {
			case "AES-GCM":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-GCM requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				var aad = optionalBytes(algorithm, "additionalData");
				var tagLen = optionalInt(algorithm, "tagLength", 128);
				checkGcmTagLength(tagLen);
				backend.aesGcmEncrypt(raw, iv, aad, tagLen, data);
			case "AES-CBC":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-CBC requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				backend.aesCbcEncrypt(raw, iv, data);
			case "AES-CTR":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-CTR requires a secret key");
				var counter = requireBytes(algorithm, "counter");
				var length = requireInt(algorithm, "length");
				backend.aesCtr(raw, counter, length, data);
			case "AES-KW":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-KW requires a secret key");
				backend.aesKwWrap(raw, data);
			case "RSA-OAEP":
				if (key.type != "public") throw CryptoError.invalidAccess("RSA-OAEP encrypt requires a public key");
				var label = optionalBytes(algorithm, "label");
				backend.rsaEncryptOaep(requireHash(key), raw, label, data);
			case _:
				throw CryptoError.notSupported('Encryption algorithm "$name" is not supported');
		}
	}

	function decryptRaw(name:String, algorithm:Dynamic, key:CryptoKey, data:Bytes):Bytes {
		var raw = requireRaw(key);
		return switch name {
			case "AES-GCM":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-GCM requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				var aad = optionalBytes(algorithm, "additionalData");
				var tagLen = optionalInt(algorithm, "tagLength", 128);
				checkGcmTagLength(tagLen);
				backend.aesGcmDecrypt(raw, iv, aad, tagLen, data);
			case "AES-CBC":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-CBC requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				backend.aesCbcDecrypt(raw, iv, data);
			case "AES-CTR":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-CTR requires a secret key");
				var counter = requireBytes(algorithm, "counter");
				var length = requireInt(algorithm, "length");
				backend.aesCtr(raw, counter, length, data);
			case "AES-KW":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-KW requires a secret key");
				backend.aesKwUnwrap(raw, data);
			case "RSA-OAEP":
				if (key.type != "private") throw CryptoError.invalidAccess("RSA-OAEP decrypt requires a private key");
				var label = optionalBytes(algorithm, "label");
				backend.rsaDecryptOaep(requireHash(key), raw, label, data);
			case _:
				throw CryptoError.notSupported('Decryption algorithm "$name" is not supported');
		}
	}

	// ---- Sign / Verify ----

	@:webbind.promise @:webbind.arrayBuffer
	public function sign(algorithm:Dynamic, key:CryptoKey, data:Bytes):Bytes {
		var name = normalizeAlgoName(algorithm);
		if (!key.hasUsage("sign")) throw CryptoError.invalidAccess("Key does not allow 'sign'");
		if (key.algoName != name) throw CryptoError.invalidAccess('Key algorithm "${key.algoName}" does not match "$name"');
		var raw = requireRaw(key);
		return switch name {
			case "HMAC":
				if (key.type != "secret") throw CryptoError.invalidAccess("HMAC requires a secret key");
				backend.hmacSign(requireHash(key), raw, data);
			case "RSASSA-PKCS1-v1_5":
				if (key.type != "private") throw CryptoError.invalidAccess("RSASSA-PKCS1-v1_5 sign requires a private key");
				backend.rsaSignPkcs1(requireHash(key), raw, data);
			case "RSA-PSS":
				if (key.type != "private") throw CryptoError.invalidAccess("RSA-PSS sign requires a private key");
				var saltLen = requireInt(algorithm, "saltLength");
				if (saltLen < 0) throw CryptoError.operationError("RSA-PSS saltLength must be non-negative");
				backend.rsaSignPss(requireHash(key), raw, saltLen, data);
			case "ECDSA":
				if (key.type != "private") throw CryptoError.invalidAccess("ECDSA sign requires a private key");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				backend.ecSign(requireCurve(key), hash, raw, data);
			case "Ed25519":
				if (key.type != "private") throw CryptoError.invalidAccess("Ed25519 sign requires a private key");
				backend.ed25519Sign(raw, data);
			case _:
				throw CryptoError.notSupported('Signing algorithm "$name" is not supported');
		}
	}

	@:webbind.promise
	public function verify(algorithm:Dynamic, key:CryptoKey, signature:Bytes, data:Bytes):Bool {
		var name = normalizeAlgoName(algorithm);
		if (!key.hasUsage("verify")) throw CryptoError.invalidAccess("Key does not allow 'verify'");
		if (key.algoName != name) throw CryptoError.invalidAccess('Key algorithm "${key.algoName}" does not match "$name"');
		var raw = requireRaw(key);
		return switch name {
			case "HMAC":
				if (key.type != "secret") throw CryptoError.invalidAccess("HMAC requires a secret key");
				KeyFormat.constantTimeEquals(backend.hmacSign(requireHash(key), raw, data), signature);
			case "RSASSA-PKCS1-v1_5":
				if (key.type != "public") throw CryptoError.invalidAccess("RSASSA-PKCS1-v1_5 verify requires a public key");
				backend.rsaVerifyPkcs1(requireHash(key), raw, signature, data);
			case "RSA-PSS":
				if (key.type != "public") throw CryptoError.invalidAccess("RSA-PSS verify requires a public key");
				var saltLen = requireInt(algorithm, "saltLength");
				if (saltLen < 0) throw CryptoError.operationError("RSA-PSS saltLength must be non-negative");
				backend.rsaVerifyPss(requireHash(key), raw, saltLen, signature, data);
			case "ECDSA":
				if (key.type != "public") throw CryptoError.invalidAccess("ECDSA verify requires a public key");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				backend.ecVerify(requireCurve(key), hash, raw, signature, data);
			case "Ed25519":
				if (key.type != "public") throw CryptoError.invalidAccess("Ed25519 verify requires a public key");
				backend.ed25519Verify(raw, signature, data);
			case _:
				throw CryptoError.notSupported('Verification algorithm "$name" is not supported');
		}
	}

	// ---- Generate Key ----

	@:webbind.promise
	public function generateKey(algorithm:Dynamic, extractable:Bool, keyUsages:Array<String>):Dynamic {
		var name = normalizeAlgoName(algorithm);
		return switch name {
			case "HMAC":
				if (!backend.available()) throw CryptoError.notSupported("HMAC key generation is not supported on this platform");
				var ops = filterUsages(keyUsages, ["sign", "verify"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for HMAC key");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var length = optionalInt(algorithm, "length", KeyFormat.hashBlockBits(hash));
				if (length <= 0) throw CryptoError.operationError("HMAC key length must be positive");
				var raw = Entropy.bytes((length + 7) >> 3);
				new CryptoKey("secret", extractable, ops, "HMAC", raw, hash, null, length);
			case "AES-GCM" | "AES-CBC" | "AES-CTR":
				if (!backend.available()) throw CryptoError.notSupported('$name key generation is not supported on this platform');
				var ops = filterUsages(keyUsages, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
				if (ops.length == 0) throw CryptoError.syntaxError('Usages cannot be empty for $name key');
				var length = requireInt(algorithm, "length");
				checkAesBits(length);
				new CryptoKey("secret", extractable, ops, name, Entropy.bytes(length >> 3), null, null, length);
			case "AES-KW":
				if (!backend.available()) throw CryptoError.notSupported("AES-KW key generation is not supported on this platform");
				var ops = filterUsages(keyUsages, ["wrapKey", "unwrapKey"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for AES-KW key");
				var length = requireInt(algorithm, "length");
				checkAesBits(length);
				new CryptoKey("secret", extractable, ops, "AES-KW", Entropy.bytes(length >> 3), null, null, length);
			case "RSASSA-PKCS1-v1_5" | "RSA-PSS":
				var all = filterUsages(keyUsages, ["sign", "verify"]);
				var privOps = intersectUsages(all, ["sign"]);
				var pubOps = intersectUsages(all, ["verify"]);
				if (privOps.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
				var modulusLength = requireInt(algorithm, "modulusLength");
				var pubExp = requireBytes(algorithm, "publicExponent");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var pair = backend.rsaGenerate(modulusLength, pubExp);
				var info = KeyFormat.rsaPublicInfo(pair.publicKey);
				({
					publicKey: new CryptoKey("public", true, pubOps, name, pair.publicKey, hash, null, info.modulusLength, info.publicExponent),
					privateKey: new CryptoKey("private", extractable, privOps, name, pair.privateKey, hash, null, info.modulusLength, info.publicExponent)
				} : CryptoKeyPair);
			case "RSA-OAEP":
				var all = filterUsages(keyUsages, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
				var pubOps = intersectUsages(all, ["encrypt", "wrapKey"]);
				var privOps = intersectUsages(all, ["decrypt", "unwrapKey"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for RSA-OAEP");
				var modulusLength = requireInt(algorithm, "modulusLength");
				var pubExp = requireBytes(algorithm, "publicExponent");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var pair = backend.rsaGenerate(modulusLength, pubExp);
				var info = KeyFormat.rsaPublicInfo(pair.publicKey);
				({
					publicKey: new CryptoKey("public", true, pubOps, "RSA-OAEP", pair.publicKey, hash, null, info.modulusLength, info.publicExponent),
					privateKey: new CryptoKey("private", extractable, privOps, "RSA-OAEP", pair.privateKey, hash, null, info.modulusLength,
						info.publicExponent)
				} : CryptoKeyPair);
			case "ECDSA":
				var all = filterUsages(keyUsages, ["sign", "verify"]);
				var privOps = intersectUsages(all, ["sign"]);
				var pubOps = intersectUsages(all, ["verify"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for ECDSA");
				var curve = normalizeCurve(Reflect.field(algorithm, "namedCurve"));
				var pair = backend.ecGenerate(curve);
				({
					publicKey: new CryptoKey("public", true, pubOps, "ECDSA", pair.publicKey, null, curve),
					privateKey: new CryptoKey("private", extractable, privOps, "ECDSA", pair.privateKey, null, curve)
				} : CryptoKeyPair);
			case "ECDH":
				var all = filterUsages(keyUsages, ["deriveKey", "deriveBits"]);
				var privOps = intersectUsages(all, ["deriveKey", "deriveBits"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for ECDH");
				var curve = normalizeCurve(Reflect.field(algorithm, "namedCurve"));
				var pair = backend.ecGenerate(curve);
				({
					publicKey: new CryptoKey("public", true, [], "ECDH", pair.publicKey, null, curve),
					privateKey: new CryptoKey("private", extractable, privOps, "ECDH", pair.privateKey, null, curve)
				} : CryptoKeyPair);
			case "Ed25519":
				var all = filterUsages(keyUsages, ["sign", "verify"]);
				var privOps = intersectUsages(all, ["sign"]);
				var pubOps = intersectUsages(all, ["verify"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for Ed25519");
				var pair = backend.ed25519Generate();
				({
					publicKey: new CryptoKey("public", true, pubOps, "Ed25519", pair.publicKey),
					privateKey: new CryptoKey("private", extractable, privOps, "Ed25519", pair.privateKey)
				} : CryptoKeyPair);
			case _:
				throw CryptoError.notSupported('Key generation algorithm "$name" is not supported');
		}
	}

	// ---- Import / Export Key ----

	@:webbind.promise
	public function importKey(format:String, keyData:Dynamic, algorithm:Dynamic, extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var name = normalizeAlgoName(algorithm);
		if (format != "raw" && format != "pkcs8" && format != "spki" && format != "jwk")
			throw CryptoError.notSupported('Unsupported key format: "$format"');
		if (format == "jwk") checkJwkCommon(keyData, extractable, keyUsages);
		return switch name {
			case "HMAC":
				var ops = filterUsages(keyUsages, ["sign", "verify"]);
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var raw = switch format {
					case "raw": asBytes(keyData, "keyData");
					case "jwk": KeyFormat.octJwkToRaw(keyData, "HMAC", hash);
					case _: throw CryptoError.notSupported('HMAC does not support format "$format"');
				};
				if (raw.length == 0) throw CryptoError.dataError("HMAC key must not be empty");
				var bits = optionalInt(algorithm, "length", raw.length * 8);
				if (bits <= 0 || bits > raw.length * 8 || bits <= (raw.length - 1) * 8)
					throw CryptoError.dataError("HMAC key length does not match key data");
				new CryptoKey("secret", extractable, ops, "HMAC", raw.sub(0, raw.length), hash, null, bits);
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW":
				var allowed = name == "AES-KW" ? ["wrapKey", "unwrapKey"] : ["encrypt", "decrypt", "wrapKey", "unwrapKey"];
				var ops = filterUsages(keyUsages, allowed);
				var raw = switch format {
					case "raw": asBytes(keyData, "keyData");
					case "jwk": KeyFormat.octJwkToRaw(keyData, name, null);
					case _: throw CryptoError.notSupported('$name does not support format "$format"');
				};
				var bits = raw.length * 8;
				checkAesBits(bits);
				new CryptoKey("secret", extractable, ops, name, raw.sub(0, raw.length), null, null, bits);
			case "PBKDF2" | "HKDF":
				if (format != "raw") throw CryptoError.notSupported('$name only supports "raw" key format');
				if (extractable) throw CryptoError.syntaxError('$name keys must not be extractable');
				var ops = filterUsages(keyUsages, ["deriveKey", "deriveBits"]);
				var raw = asBytes(keyData, "keyData");
				new CryptoKey("secret", false, ops, name, raw.sub(0, raw.length));
			case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var pubAllowed = name == "RSA-OAEP" ? ["encrypt", "wrapKey"] : ["verify"];
				var privAllowed = name == "RSA-OAEP" ? ["decrypt", "unwrapKey"] : ["sign"];
				switch format {
					case "spki":
						var ops = filterUsages(keyUsages, pubAllowed);
						var pkcs1 = KeyFormat.rsaSpkiToPublic(asBytes(keyData, "keyData"));
						var info = KeyFormat.rsaPublicInfo(pkcs1);
						new CryptoKey("public", extractable, ops, name, pkcs1, hash, null, info.modulusLength, info.publicExponent);
					case "pkcs8":
						var ops = filterUsages(keyUsages, privAllowed);
						var pkcs1 = KeyFormat.rsaPkcs8ToPrivate(asBytes(keyData, "keyData"));
						var info = KeyFormat.rsaPrivateInfo(pkcs1);
						new CryptoKey("private", extractable, ops, name, pkcs1, hash, null, info.modulusLength, info.publicExponent);
					case "jwk":
						var algStr:Null<String> = Reflect.field(keyData, "alg");
						if (algStr != null && algStr != KeyFormat.jwkRsaAlg(name, hash))
							throw CryptoError.dataError('RSA JWK alg "$algStr" does not match "$name"/"$hash"');
						var parsed = KeyFormat.rsaJwkToKey(keyData);
						var ops = filterUsages(keyUsages, parsed.isPrivate ? privAllowed : pubAllowed);
						new CryptoKey(parsed.isPrivate ? "private" : "public", extractable, ops, name, parsed.pkcs1, hash, null, parsed.modulusLength,
							parsed.publicExponent);
					case _:
						throw CryptoError.notSupported('$name does not support format "$format"');
				}
			case "ECDSA" | "ECDH":
				var curve = normalizeCurve(Reflect.field(algorithm, "namedCurve"));
				var coord = KeyFormat.curveCoordBytes(curve);
				var pubAllowed = name == "ECDSA" ? ["verify"] : [];
				var privAllowed = name == "ECDSA" ? ["sign"] : ["deriveKey", "deriveBits"];
				switch format {
					case "raw":
						var ops = filterUsages(keyUsages, pubAllowed);
						var raw = asBytes(keyData, "keyData");
						if (raw.length != 1 + 2 * coord || raw.get(0) != 4) throw CryptoError.dataError("Invalid raw EC public key");
						new CryptoKey("public", extractable, ops, name, raw.sub(0, raw.length), null, curve);
					case "spki":
						var ops = filterUsages(keyUsages, pubAllowed);
						var raw = KeyFormat.ecSpkiToPublic(curve, asBytes(keyData, "keyData"));
						new CryptoKey("public", extractable, ops, name, raw, null, curve);
					case "pkcs8":
						var ops = filterUsages(keyUsages, privAllowed);
						var raw = KeyFormat.ecPkcs8ToPrivate(curve, asBytes(keyData, "keyData"));
						new CryptoKey("private", extractable, ops, name, raw, null, curve);
					case "jwk":
						var parsed = KeyFormat.ecJwkToKey(curve, keyData);
						var ops = filterUsages(keyUsages, parsed.isPrivate ? privAllowed : pubAllowed);
						new CryptoKey(parsed.isPrivate ? "private" : "public", extractable, ops, name, parsed.raw, null, curve);
					case _:
						throw CryptoError.notSupported('$name does not support format "$format"');
				}
			case "Ed25519":
				switch format {
					case "raw":
						var ops = filterUsages(keyUsages, ["verify"]);
						var raw = asBytes(keyData, "keyData");
						if (raw.length != 32) throw CryptoError.dataError("Invalid Ed25519 public key length");
						new CryptoKey("public", extractable, ops, "Ed25519", raw.sub(0, 32));
					case "spki":
						var ops = filterUsages(keyUsages, ["verify"]);
						new CryptoKey("public", extractable, ops, "Ed25519", KeyFormat.ed25519SpkiToPublic(asBytes(keyData, "keyData")));
					case "pkcs8":
						var ops = filterUsages(keyUsages, ["sign"]);
						new CryptoKey("private", extractable, ops, "Ed25519", KeyFormat.ed25519Pkcs8ToPrivate(asBytes(keyData, "keyData")));
					case "jwk":
						var kty:Null<String> = Reflect.field(keyData, "kty");
						var crv:Null<String> = Reflect.field(keyData, "crv");
						if (kty != "OKP" || crv != "Ed25519") throw CryptoError.dataError("Expected OKP/Ed25519 JWK");
						var dStr:Null<String> = Reflect.field(keyData, "d");
						if (dStr != null) {
							var d = KeyFormat.b64UrlDecode(dStr);
							if (d.length != 32) throw CryptoError.dataError("Invalid Ed25519 private key length");
							var ops = filterUsages(keyUsages, ["sign"]);
							new CryptoKey("private", extractable, ops, "Ed25519", d);
						} else {
							var xStr:Null<String> = Reflect.field(keyData, "x");
							if (xStr == null) throw CryptoError.dataError("Ed25519 JWK missing x");
							var x = KeyFormat.b64UrlDecode(xStr);
							if (x.length != 32) throw CryptoError.dataError("Invalid Ed25519 public key length");
							var ops = filterUsages(keyUsages, ["verify"]);
							new CryptoKey("public", extractable, ops, "Ed25519", x);
						}
					case _:
						throw CryptoError.notSupported('Ed25519 does not support format "$format"');
				}
			case _:
				throw CryptoError.notSupported('Key import algorithm "$name" is not supported');
		}
	}

	@:webbind.promise @:webbind.arrayBuffer
	public function exportKey(format:String, key:CryptoKey):Dynamic {
		if (!key.extractable) throw CryptoError.invalidAccess("Key is not extractable");
		var raw = requireRaw(key);
		return switch format {
			case "raw":
				switch key.algoName {
					case "HMAC" | "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW":
						raw.sub(0, raw.length);
					case "ECDSA" | "ECDH" | "Ed25519":
						if (key.type != "public") throw CryptoError.invalidAccess("Raw export is only supported for public asymmetric keys");
						raw.sub(0, raw.length);
					case _:
						throw CryptoError.notSupported('Format "raw" is not supported for ${key.algoName}');
				}
			case "spki":
				if (key.type != "public") throw CryptoError.invalidAccess('Format "spki" requires a public key');
				switch key.algoName {
					case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP": KeyFormat.rsaPublicToSpki(raw);
					case "ECDSA" | "ECDH": KeyFormat.ecPublicToSpki(requireCurve(key), raw);
					case "Ed25519": KeyFormat.ed25519PublicToSpki(raw);
					case _: throw CryptoError.notSupported('Format "spki" is not supported for ${key.algoName}');
				}
			case "pkcs8":
				if (key.type != "private") throw CryptoError.invalidAccess('Format "pkcs8" requires a private key');
				switch key.algoName {
					case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP": KeyFormat.rsaPrivateToPkcs8(raw);
					case "ECDSA" | "ECDH": KeyFormat.ecPrivateToPkcs8(requireCurve(key), raw);
					case "Ed25519": KeyFormat.ed25519PrivateToPkcs8(raw);
					case _: throw CryptoError.notSupported('Format "pkcs8" is not supported for ${key.algoName}');
				}
			case "jwk":
				switch key.algoName {
					case "HMAC" | "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW":
						KeyFormat.octToJwk(raw, key.algoName, key.hashName, key.extractable, key.usages);
					case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
						if (key.type == "public") KeyFormat.rsaPublicToJwk(raw, key.algoName, requireHash(key), key.extractable, key.usages)
						else KeyFormat.rsaPrivateToJwk(raw, key.algoName, requireHash(key), key.extractable, key.usages);
					case "ECDSA" | "ECDH":
						if (key.type == "public") KeyFormat.ecPublicToJwk(requireCurve(key), raw, key.extractable, key.usages)
						else KeyFormat.ecPrivateToJwk(requireCurve(key), raw, key.extractable, key.usages);
					case "Ed25519":
						if (key.type == "public") {kty: "OKP", crv: "Ed25519", x: KeyFormat.b64UrlEncode(raw), ext: key.extractable, key_ops: key.usages}
						else throw CryptoError.notSupported("Ed25519 private JWK export requires public x coordinate");
					case _:
						throw CryptoError.notSupported('Format "jwk" is not supported for ${key.algoName}');
				}
			case _:
				throw CryptoError.notSupported('Unsupported export format: "$format"');
		}
	}

	// ---- Derive Bits / Derive Key ----

	@:webbind.promise @:webbind.arrayBuffer
	public function deriveBits(algorithm:Dynamic, baseKey:CryptoKey, ?length:Null<Int>):Bytes {
		if (!baseKey.hasUsage("deriveBits")) throw CryptoError.invalidAccess("Key does not allow 'deriveBits'");
		return deriveBitsRaw(algorithm, baseKey, length);
	}

	@:webbind.promise
	public function deriveKey(algorithm:Dynamic, baseKey:CryptoKey, derivedKeyType:Dynamic, extractable:Bool, keyUsages:Array<String>):CryptoKey {
		if (!baseKey.hasUsage("deriveKey")) throw CryptoError.invalidAccess("Key does not allow 'deriveKey'");
		var targetName = normalizeAlgoName(derivedKeyType);
		var bits = switch targetName {
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW":
				var l = requireInt(derivedKeyType, "length");
				checkAesBits(l);
				l;
			case "HMAC":
				var hash = normalizeHash(Reflect.field(derivedKeyType, "hash"));
				var l = optionalInt(derivedKeyType, "length", KeyFormat.hashBlockBits(hash));
				if (l <= 0) throw CryptoError.operationError("HMAC key length must be positive");
				l;
			case _:
				throw CryptoError.notSupported('Cannot derive key of type "$targetName"');
		};
		var derived = deriveBitsRaw(algorithm, baseKey, bits);
		return importKey("raw", derived, derivedKeyType, extractable, keyUsages);
	}

	function deriveBitsRaw(algorithm:Dynamic, baseKey:CryptoKey, length:Null<Int>):Bytes {
		var name = normalizeAlgoName(algorithm);
		if (baseKey.algoName != name) throw CryptoError.invalidAccess('Key algorithm "${baseKey.algoName}" does not match "$name"');
		var raw = requireRaw(baseKey);
		return switch name {
			case "PBKDF2":
				if (length == null || length < 0 || length % 8 != 0) throw CryptoError.operationError("PBKDF2 length must be a non-negative multiple of 8");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var salt = requireBytes(algorithm, "salt");
				var iterations = requireInt(algorithm, "iterations");
				if (iterations <= 0) throw CryptoError.operationError("PBKDF2 iterations must be positive");
				backend.pbkdf2(hash, raw, salt, iterations, length >> 3);
			case "HKDF":
				if (length == null || length < 0 || length % 8 != 0) throw CryptoError.operationError("HKDF length must be a non-negative multiple of 8");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var salt = requireBytes(algorithm, "salt");
				var info = requireBytes(algorithm, "info");
				backend.hkdf(hash, raw, salt, info, length >> 3);
			case "ECDH":
				if (baseKey.type != "private") throw CryptoError.invalidAccess("ECDH baseKey must be a private key");
				var pubDyn:Dynamic = Reflect.field(algorithm, "public");
				if (!Std.isOfType(pubDyn, CryptoKey)) throw CryptoError.invalidAccess("ECDH requires a public CryptoKey");
				var pubKey:CryptoKey = cast pubDyn;
				if (pubKey.type != "public" || pubKey.algoName != "ECDH") throw CryptoError.invalidAccess("ECDH public parameter must be an ECDH public key");
				var curve = requireCurve(baseKey);
				if (pubKey.namedCurve != curve) throw CryptoError.invalidAccess("ECDH key curves do not match");
				var secret = backend.ecdhDerive(curve, raw, requireRaw(pubKey));
				if (length == null) return secret;
				if (length < 0 || length > secret.length * 8) throw CryptoError.operationError("ECDH length out of range");
				if (length == 0) return Bytes.alloc(0);
				var byteLen = (length + 7) >> 3;
				var out = secret.sub(0, byteLen);
				var rem = length & 7;
				if (rem != 0) out.set(byteLen - 1, out.get(byteLen - 1) & (0xff << (8 - rem)));
				out;
			case _:
				throw CryptoError.notSupported('Key derivation algorithm "$name" is not supported');
		}
	}

	// ---- Wrap / Unwrap Key ----

	@:webbind.promise @:webbind.arrayBuffer
	public function wrapKey(format:String, key:CryptoKey, wrappingKey:CryptoKey, wrapAlgorithm:Dynamic):Bytes {
		var name = normalizeAlgoName(wrapAlgorithm);
		if (!wrappingKey.hasUsage("wrapKey")) throw CryptoError.invalidAccess("Wrapping key does not allow 'wrapKey'");
		if (wrappingKey.algoName != name) throw CryptoError.invalidAccess('Wrapping key algorithm "${wrappingKey.algoName}" does not match "$name"');
		var exported = exportKey(format, key);
		var payload = format == "jwk" ? Bytes.ofString(Json.stringify(exported)) : asBytes(exported, "exported");
		return encryptRaw(name, wrapAlgorithm, wrappingKey, payload);
	}

	@:webbind.promise
	public function unwrapKey(format:String, wrappedKey:Bytes, unwrappingKey:CryptoKey, unwrapAlgorithm:Dynamic, unwrappedKeyAlgorithm:Dynamic,
			extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var name = normalizeAlgoName(unwrapAlgorithm);
		if (!unwrappingKey.hasUsage("unwrapKey")) throw CryptoError.invalidAccess("Unwrapping key does not allow 'unwrapKey'");
		if (unwrappingKey.algoName != name) throw CryptoError.invalidAccess('Unwrapping key algorithm "${unwrappingKey.algoName}" does not match "$name"');
		var plain = decryptRaw(name, unwrapAlgorithm, unwrappingKey, wrappedKey);
		var data:Dynamic = if (format == "jwk") {
			try Json.parse(plain.toString()) catch (_:Dynamic) throw CryptoError.dataError("Unwrapped JWK is not valid JSON");
		} else plain;
		return importKey(format, data, unwrappedKeyAlgorithm, extractable, keyUsages);
	}

	// ---- Normalization & Validation helpers ----

	static function normalizeAlgoName(alg:Dynamic):String {
		var raw:Null<String> = Std.isOfType(alg, String) ? (cast alg : String) : (alg != null ? Reflect.field(alg, "name") : null);
		if (raw == null || !Std.isOfType(raw, String)) throw CryptoError.notSupported("Missing algorithm name");
		return switch raw.toUpperCase() {
			case "SHA-1": "SHA-1";
			case "SHA-256": "SHA-256";
			case "SHA-384": "SHA-384";
			case "SHA-512": "SHA-512";
			case "HMAC": "HMAC";
			case "AES-GCM": "AES-GCM";
			case "AES-CBC": "AES-CBC";
			case "AES-CTR": "AES-CTR";
			case "AES-KW": "AES-KW";
			case "PBKDF2": "PBKDF2";
			case "HKDF": "HKDF";
			case "RSASSA-PKCS1-V1_5": "RSASSA-PKCS1-v1_5";
			case "RSA-PSS": "RSA-PSS";
			case "RSA-OAEP": "RSA-OAEP";
			case "ECDSA": "ECDSA";
			case "ECDH": "ECDH";
			case "ED25519": "Ed25519";
			case _: throw CryptoError.notSupported('Unrecognized algorithm name: "$raw"');
		}
	}

	static function normalizeHash(alg:Dynamic):String {
		var h = normalizeAlgoName(alg);
		return switch h {
			case "SHA-1" | "SHA-256" | "SHA-384" | "SHA-512": h;
			case _: throw CryptoError.notSupported('Unsupported digest algorithm: "$h"');
		}
	}

	static function normalizeCurve(curve:Dynamic):String {
		if (curve == null || !Std.isOfType(curve, String)) throw CryptoError.notSupported("Missing namedCurve");
		var c:String = cast curve;
		return switch c {
			case "P-256" | "P-384" | "P-521": c;
			case _: throw CryptoError.notSupported('Unsupported named curve: "$c"');
		}
	}

	static function checkAesBits(bits:Int):Void {
		if (bits != 128 && bits != 192 && bits != 256) throw CryptoError.operationError('Invalid AES key length: $bits');
	}

	static function checkGcmTagLength(bits:Int):Void {
		switch bits {
			case 32 | 64 | 96 | 104 | 112 | 120 | 128:
			case _: throw CryptoError.operationError('Invalid AES-GCM tagLength: $bits');
		}
	}

	static function filterUsages(requested:Array<String>, allowed:Array<String>):Array<String> {
		var out:Array<String> = [];
		for (u in requested) {
			if (allowed.indexOf(u) < 0) throw CryptoError.syntaxError('Unsupported key usage "$u"');
			if (out.indexOf(u) < 0) out.push(u);
		}
		return out;
	}

	static function intersectUsages(usages:Array<String>, subset:Array<String>):Array<String>
		return [for (u in usages) if (subset.indexOf(u) >= 0) u];

	static function checkJwkCommon(jwk:Dynamic, extractable:Bool, usages:Array<String>):Void {
		if (jwk == null || Std.isOfType(jwk, Bytes) || Std.isOfType(jwk, String)) throw CryptoError.dataError("JWK keyData must be an object");
		var ext:Dynamic = Reflect.field(jwk, "ext");
		if (ext != null && ext == false && extractable) throw CryptoError.dataError("JWK ext is false but extractable is true");
		var keyOps:Dynamic = Reflect.field(jwk, "key_ops");
		if (keyOps != null && Std.isOfType(keyOps, Array)) {
			var arr:Array<Dynamic> = cast keyOps;
			for (u in usages) if (arr.indexOf(u) < 0) throw CryptoError.dataError('Requested usage "$u" is not permitted by JWK key_ops');
		}
	}

	static function requireRaw(key:CryptoKey):Bytes {
		var r = key.raw;
		if (r == null) throw CryptoError.operationError("Key has no raw material");
		return r;
	}

	static function requireHash(key:CryptoKey):String {
		var h = key.hashName;
		if (h == null) throw CryptoError.operationError("Key has no hash algorithm");
		return h;
	}

	static function requireCurve(key:CryptoKey):String {
		var c = key.namedCurve;
		if (c == null) throw CryptoError.operationError("Key has no namedCurve");
		return c;
	}

	static function asBytes(v:Dynamic, name:String):Bytes {
		if (Std.isOfType(v, Bytes)) return cast v;
		throw CryptoError.dataError('Expected binary data for $name');
	}

	static function requireBytes(obj:Dynamic, field:String):Bytes {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (Std.isOfType(v, Bytes)) return cast v;
		throw CryptoError.dataError('Missing binary field "$field"');
	}

	static function optionalBytes(obj:Dynamic, field:String):Null<Bytes> {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (v == null) return null;
		if (Std.isOfType(v, Bytes)) return cast v;
		throw CryptoError.dataError('Field "$field" must be binary data');
	}

	static function requireInt(obj:Dynamic, field:String):Int {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (v == null || (!Std.isOfType(v, Int) && !Std.isOfType(v, Float))) throw CryptoError.dataError('Missing numeric field "$field"');
		return Std.int(v);
	}

	static function optionalInt(obj:Dynamic, field:String, fallback:Int):Int {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (v == null) return fallback;
		if (!Std.isOfType(v, Int) && !Std.isOfType(v, Float)) throw CryptoError.dataError('Field "$field" must be numeric');
		return Std.int(v);
	}
}
