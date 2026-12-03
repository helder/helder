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
		var name = normalizeAlgoName(algorithm);
		return switch name {
			case "SHA-1" | "SHA-256" | "SHA-384" | "SHA-512": backend.digest(name, data);
			case "SHA3-256": Keccak.sha3_256(data);
			case "SHA3-384": Keccak.sha3_384(data);
			case "SHA3-512": Keccak.sha3_512(data);
			case "cSHAKE128" | "cSHAKE256":
				var outLen = requireEnforceUint32(algorithm, "outputLength");
				var fnName = optionalBytes(algorithm, "functionName");
				var cust = optionalBytes(algorithm, "customization");
				Keccak.cshake(name == "cSHAKE128" ? 128 : 256, data, outLen, fnName, cust);
			case _:
				throw CryptoError.notSupported('Unsupported digest algorithm: "$name"');
		}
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
			case "AES-OCB":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-OCB requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				var aad = optionalBytes(algorithm, "additionalData");
				var tagLen = optionalInt(algorithm, "tagLength", 128);
				checkOcbTagLength(tagLen);
				backend.aesOcbEncrypt(raw, iv, aad, tagLen, data);
			case "ChaCha20-Poly1305":
				if (key.type != "secret") throw CryptoError.invalidAccess("ChaCha20-Poly1305 requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				var aad = optionalBytes(algorithm, "additionalData");
				var tagLen = optionalInt(algorithm, "tagLength", 128);
				if (tagLen != 128) throw CryptoError.operationError('Invalid ChaCha20-Poly1305 tagLength: $tagLen');
				ChaCha20.encrypt(raw, iv, aad, data);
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
			case "AES-OCB":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-OCB requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				var aad = optionalBytes(algorithm, "additionalData");
				var tagLen = optionalInt(algorithm, "tagLength", 128);
				checkOcbTagLength(tagLen);
				backend.aesOcbDecrypt(raw, iv, aad, tagLen, data);
			case "ChaCha20-Poly1305":
				if (key.type != "secret") throw CryptoError.invalidAccess("ChaCha20-Poly1305 requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				var aad = optionalBytes(algorithm, "additionalData");
				var tagLen = optionalInt(algorithm, "tagLength", 128);
				if (tagLen != 128) throw CryptoError.operationError('Invalid ChaCha20-Poly1305 tagLength: $tagLen');
				ChaCha20.decrypt(raw, iv, aad, data);
			case "AES-CBC":
				if (key.type != "secret") throw CryptoError.invalidAccess("AES-CBC requires a secret key");
				var iv = requireBytes(algorithm, "iv");
				backend.aesCbcDecryptStrict(raw, iv, data);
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
			case "Ed448":
				if (key.type != "private") throw CryptoError.invalidAccess("Ed448 sign requires a private key");
				var ctx = optionalBytes(algorithm, "context");
				Curve448.ed448Sign(raw, data, ctx);
			case "KMAC128" | "KMAC256":
				if (key.type != "secret") throw CryptoError.invalidAccess('$name requires a secret key');
				var outLen = requireEnforceUint32(algorithm, "outputLength");
				var cust = optionalBytes(algorithm, "customization");
				Keccak.kmac(name == "KMAC128" ? 128 : 256, raw, data, outLen, cust);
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
			case "Ed448":
				if (key.type != "public") throw CryptoError.invalidAccess("Ed448 verify requires a public key");
				var ctx = optionalBytes(algorithm, "context");
				Curve448.ed448Verify(raw, signature, data, ctx);
			case "KMAC128" | "KMAC256":
				if (key.type != "secret") throw CryptoError.invalidAccess('$name requires a secret key');
				var outLen = requireEnforceUint32(algorithm, "outputLength");
				var cust = optionalBytes(algorithm, "customization");
				KeyFormat.constantTimeEquals(Keccak.kmac(name == "KMAC128" ? 128 : 256, raw, data, outLen, cust), signature);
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
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var length = optionalEnforceUint32(algorithm, "length", KeyFormat.hashBlockBits(hash));
				if (!backend.available()) throw CryptoError.notSupported("HMAC key generation is not supported on this platform");
				var ops = filterUsages(keyUsages, ["sign", "verify"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for HMAC key");
				if (length <= 0) throw CryptoError.operationError("HMAC key length must be positive");
				var raw = Entropy.bytes((length + 7) >> 3);
				new CryptoKey("secret", extractable, ops, "HMAC", raw, hash, null, length);
			case "KMAC128" | "KMAC256":
				var defBits = name == "KMAC128" ? 128 : 256;
				var length = optionalEnforceUint32(algorithm, "length", defBits);
				var ops = filterUsages(keyUsages, ["sign", "verify"]);
				if (ops.length == 0) throw CryptoError.syntaxError('Usages cannot be empty for $name key');
				if (length <= 0) throw CryptoError.operationError('$name key length must be positive');
				var raw = Entropy.bytes((length + 7) >> 3);
				new CryptoKey("secret", extractable, ops, name, raw, null, null, length);
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-OCB":
				var length = requireEnforceUint16(algorithm, "length");
				checkAesBits(length);
				if (!backend.available()) throw CryptoError.notSupported('$name key generation is not supported on this platform');
				var ops = filterUsages(keyUsages, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
				if (ops.length == 0) throw CryptoError.syntaxError('Usages cannot be empty for $name key');
				new CryptoKey("secret", extractable, ops, name, Entropy.bytes(length >> 3), null, null, length);
			case "AES-KW":
				var length = requireEnforceUint16(algorithm, "length");
				checkAesBits(length);
				if (!backend.available()) throw CryptoError.notSupported("AES-KW key generation is not supported on this platform");
				var ops = filterUsages(keyUsages, ["wrapKey", "unwrapKey"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for AES-KW key");
				new CryptoKey("secret", extractable, ops, "AES-KW", Entropy.bytes(length >> 3), null, null, length);
			case "ChaCha20-Poly1305":
				var ops = filterUsages(keyUsages, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for ChaCha20-Poly1305 key");
				new CryptoKey("secret", extractable, ops, "ChaCha20-Poly1305", Entropy.bytes(32));
			case "RSASSA-PKCS1-v1_5" | "RSA-PSS":
				var modulusLength = requireEnforceUint32(algorithm, "modulusLength");
				var pubExp = requireBytes(algorithm, "publicExponent");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				checkRsaGenParams(modulusLength, pubExp);
				var all = filterUsages(keyUsages, ["sign", "verify"]);
				var privOps = intersectUsages(all, ["sign"]);
				var pubOps = intersectUsages(all, ["verify"]);
				if (privOps.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
				var pair = rsaGenerateChecked(modulusLength, pubExp);
				var info = KeyFormat.rsaPublicInfo(pair.publicKey);
				({
					publicKey: new CryptoKey("public", true, pubOps, name, pair.publicKey, hash, null, info.modulusLength, info.publicExponent),
					privateKey: new CryptoKey("private", extractable, privOps, name, pair.privateKey, hash, null, info.modulusLength, info.publicExponent)
				} : CryptoKeyPair);
			case "RSA-OAEP":
				var modulusLength = requireEnforceUint32(algorithm, "modulusLength");
				var pubExp = requireBytes(algorithm, "publicExponent");
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				checkRsaGenParams(modulusLength, pubExp);
				var all = filterUsages(keyUsages, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
				var pubOps = intersectUsages(all, ["encrypt", "wrapKey"]);
				var privOps = intersectUsages(all, ["decrypt", "unwrapKey"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for RSA-OAEP");
				var pair = rsaGenerateChecked(modulusLength, pubExp);
				var info = KeyFormat.rsaPublicInfo(pair.publicKey);
				({
					publicKey: new CryptoKey("public", true, pubOps, "RSA-OAEP", pair.publicKey, hash, null, info.modulusLength, info.publicExponent),
					privateKey: new CryptoKey("private", extractable, privOps, "RSA-OAEP", pair.privateKey, hash, null, info.modulusLength,
						info.publicExponent)
				} : CryptoKeyPair);
			case "ECDSA":
				var curve = normalizeCurve(Reflect.field(algorithm, "namedCurve"));
				var all = filterUsages(keyUsages, ["sign", "verify"]);
				var privOps = intersectUsages(all, ["sign"]);
				var pubOps = intersectUsages(all, ["verify"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for ECDSA");
				var pair = backend.ecGenerate(curve);
				({
					publicKey: new CryptoKey("public", true, pubOps, "ECDSA", pair.publicKey, null, curve),
					privateKey: new CryptoKey("private", extractable, privOps, "ECDSA", pair.privateKey, null, curve)
				} : CryptoKeyPair);
			case "ECDH":
				var curve = normalizeCurve(Reflect.field(algorithm, "namedCurve"));
				var all = filterUsages(keyUsages, ["deriveKey", "deriveBits"]);
				var privOps = intersectUsages(all, ["deriveKey", "deriveBits"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for ECDH");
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
			case "X25519":
				var all = filterUsages(keyUsages, ["deriveKey", "deriveBits"]);
				var privOps = intersectUsages(all, ["deriveKey", "deriveBits"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for X25519");
				var pair = Curve25519.x25519Generate();
				({
					publicKey: new CryptoKey("public", true, [], "X25519", pair.publicKey),
					privateKey: new CryptoKey("private", extractable, privOps, "X25519", pair.privateKey)
				} : CryptoKeyPair);
			case "Ed448":
				var all = filterUsages(keyUsages, ["sign", "verify"]);
				var privOps = intersectUsages(all, ["sign"]);
				var pubOps = intersectUsages(all, ["verify"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for Ed448");
				var pair = Curve448.ed448Generate();
				({
					publicKey: new CryptoKey("public", true, pubOps, "Ed448", pair.publicKey),
					privateKey: new CryptoKey("private", extractable, privOps, "Ed448", pair.privateKey)
				} : CryptoKeyPair);
			case "X448":
				var all = filterUsages(keyUsages, ["deriveKey", "deriveBits"]);
				var privOps = intersectUsages(all, ["deriveKey", "deriveBits"]);
				if (privOps.length == 0) throw CryptoError.syntaxError("Private key usages cannot be empty for X448");
				var pair = Curve448.x448Generate();
				({
					publicKey: new CryptoKey("public", true, [], "X448", pair.publicKey),
					privateKey: new CryptoKey("private", extractable, privOps, "X448", pair.privateKey)
				} : CryptoKeyPair);
			case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024":
				var all = filterUsages(keyUsages, ["encapsulateBits", "encapsulateKey", "decapsulateBits", "decapsulateKey"]);
				var pubOps = intersectUsages(all, ["encapsulateBits", "encapsulateKey"]);
				var privOps = intersectUsages(all, ["decapsulateBits", "decapsulateKey"]);
				if (privOps.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
				var pair = MlKem.generate(name);
				({
					publicKey: new CryptoKey("public", true, pubOps, name, pair.publicKey),
					privateKey: new CryptoKey("private", extractable, privOps, name, pair.privateKey)
				} : CryptoKeyPair);
			case "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384":
				var all = filterUsages(keyUsages, ["encapsulateBits", "encapsulateKey", "decapsulateBits", "decapsulateKey"]);
				var pubOps = intersectUsages(all, ["encapsulateBits", "encapsulateKey"]);
				var privOps = intersectUsages(all, ["decapsulateBits", "decapsulateKey"]);
				if (privOps.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
				var pair = HybridKem.generate(name);
				({
					publicKey: new CryptoKey("public", true, pubOps, name, pair.publicKey),
					privateKey: new CryptoKey("private", extractable, privOps, name, pair.privateKey)
				} : CryptoKeyPair);
			case _:
				throw CryptoError.notSupported('Key generation algorithm "$name" is not supported');
		}
	}

	// ---- Import / Export Key ----

	@:webbind.promise
	public function importKey(format:String, keyData:Dynamic, algorithm:Dynamic, extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var name = normalizeAlgoName(algorithm);
		if (format != "raw" && format != "raw-secret" && format != "raw-public" && format != "raw-seed" && format != "pkcs8" && format != "spki" && format != "jwk")
			throw CryptoError.notSupported('Unsupported key format: "$format"');
		if (format == "jwk") checkJwkCommon(keyData, extractable, keyUsages);
		return switch name {
			case "HMAC":
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var ops = filterUsages(keyUsages, ["sign", "verify"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for HMAC key");
				var raw = switch format {
					case "raw" | "raw-secret": asBytes(keyData, "keyData");
					case "jwk":
						checkJwkUse(keyData, "sig");
						KeyFormat.octJwkToRaw(keyData, "HMAC", hash);
					case _: throw CryptoError.notSupported('HMAC does not support format "$format"');
				};
				if (raw.length == 0) throw CryptoError.dataError("HMAC key must not be empty");
				var bits = optionalEnforceUint32(algorithm, "length", raw.length * 8);
				if (bits <= 0 || bits > raw.length * 8 || bits <= (raw.length - 1) * 8)
					throw CryptoError.dataError("HMAC key length does not match key data");
				new CryptoKey("secret", extractable, ops, "HMAC", raw.sub(0, raw.length), hash, null, bits);
			case "KMAC128" | "KMAC256":
				var ops = filterUsages(keyUsages, ["sign", "verify"]);
				if (ops.length == 0) throw CryptoError.syntaxError('Usages cannot be empty for $name key');
				var raw = switch format {
					case "raw" | "raw-secret": asBytes(keyData, "keyData");
					case "jwk":
						checkJwkUse(keyData, "sig");
						KeyFormat.octJwkToRaw(keyData, name, null);
					case _: throw CryptoError.notSupported('$name does not support format "$format"');
				};
				var bits = optionalEnforceUint32(algorithm, "length", raw.length * 8);
				if (bits > raw.length * 8 || (raw.length > 0 && bits <= (raw.length - 1) * 8))
					throw CryptoError.dataError('$name key length does not match key data');
				new CryptoKey("secret", extractable, ops, name, raw.sub(0, raw.length), null, null, bits);
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB":
				var allowed = name == "AES-KW" ? ["wrapKey", "unwrapKey"] : ["encrypt", "decrypt", "wrapKey", "unwrapKey"];
				var ops = filterUsages(keyUsages, allowed);
				if (ops.length == 0) throw CryptoError.syntaxError('Usages cannot be empty for $name key');
				var raw = switch format {
					case "raw" | "raw-secret": asBytes(keyData, "keyData");
					case "jwk":
						checkJwkUse(keyData, "enc");
						KeyFormat.octJwkToRaw(keyData, name, null);
					case _: throw CryptoError.notSupported('$name does not support format "$format"');
				};
				var bits = raw.length * 8;
				if (bits != 128 && bits != 192 && bits != 256) throw CryptoError.dataError('Invalid AES key length: $bits');
				new CryptoKey("secret", extractable, ops, name, raw.sub(0, raw.length), null, null, bits);
			case "ChaCha20-Poly1305":
				var ops = filterUsages(keyUsages, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
				if (ops.length == 0) throw CryptoError.syntaxError("Usages cannot be empty for ChaCha20-Poly1305 key");
				var raw = switch format {
					case "raw" | "raw-secret": asBytes(keyData, "keyData");
					case "jwk":
						checkJwkUse(keyData, "enc");
						KeyFormat.octJwkToRaw(keyData, "ChaCha20-Poly1305", null);
					case _: throw CryptoError.notSupported('ChaCha20-Poly1305 does not support format "$format"');
				};
				if (raw.length != 32) throw CryptoError.dataError('Invalid ChaCha20-Poly1305 key length: ${raw.length * 8}');
				new CryptoKey("secret", extractable, ops, "ChaCha20-Poly1305", raw.sub(0, 32));
			case "PBKDF2" | "HKDF":
				if (format != "raw" && format != "raw-secret") throw CryptoError.notSupported('$name only supports "raw" key format');
				if (extractable) throw CryptoError.syntaxError('$name keys must not be extractable');
				var ops = filterUsages(keyUsages, ["deriveKey", "deriveBits"]);
				if (ops.length == 0) throw CryptoError.syntaxError('Usages cannot be empty for $name key');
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
						if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
						var pkcs1 = KeyFormat.rsaPkcs8ToPrivate(asBytes(keyData, "keyData"));
						var info = KeyFormat.rsaPrivateInfo(pkcs1);
						new CryptoKey("private", extractable, ops, name, pkcs1, hash, null, info.modulusLength, info.publicExponent);
					case "jwk":
						checkJwkUse(keyData, name == "RSA-OAEP" ? "enc" : "sig");
						var algStr:Null<String> = Reflect.field(keyData, "alg");
						if (algStr != null && algStr != KeyFormat.jwkRsaAlg(name, hash))
							throw CryptoError.dataError('RSA JWK alg "$algStr" does not match "$name"/"$hash"');
						var parsed = KeyFormat.rsaJwkToKey(keyData);
						var ops = filterUsages(keyUsages, parsed.isPrivate ? privAllowed : pubAllowed);
						if (parsed.isPrivate && ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
						new CryptoKey(parsed.isPrivate ? "private" : "public", extractable, ops, name, parsed.pkcs1, hash, null, parsed.modulusLength,
							parsed.publicExponent);
					case _:
						throw CryptoError.notSupported('$name does not support format "$format"');
				}
			case "ECDSA" | "ECDH":
				var curve = normalizeCurve(Reflect.field(algorithm, "namedCurve"));
				var pubAllowed = name == "ECDSA" ? ["verify"] : [];
				var privAllowed = name == "ECDSA" ? ["sign"] : ["deriveKey", "deriveBits"];
				switch format {
					case "raw" | "raw-public":
						var ops = filterUsages(keyUsages, pubAllowed);
						var raw = KeyFormat.ecDecodePoint(curve, asBytes(keyData, "keyData"));
						new CryptoKey("public", extractable, ops, name, raw, null, curve);
					case "spki":
						var ops = filterUsages(keyUsages, pubAllowed);
						var raw = KeyFormat.ecSpkiToPublic(curve, asBytes(keyData, "keyData"));
						new CryptoKey("public", extractable, ops, name, raw, null, curve);
					case "pkcs8":
						var ops = filterUsages(keyUsages, privAllowed);
						if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
						var raw = KeyFormat.ecPkcs8ToPrivate(curve, asBytes(keyData, "keyData"));
						new CryptoKey("private", extractable, ops, name, raw, null, curve);
					case "jwk":
						checkJwkUse(keyData, name == "ECDSA" ? "sig" : "enc");
						var parsed = KeyFormat.ecJwkToKey(curve, keyData);
						var ops = filterUsages(keyUsages, parsed.isPrivate ? privAllowed : pubAllowed);
						if (parsed.isPrivate && ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $name');
						new CryptoKey(parsed.isPrivate ? "private" : "public", extractable, ops, name, parsed.raw, null, curve);
					case _:
						throw CryptoError.notSupported('$name does not support format "$format"');
				}
			case "Ed25519":
				importOkpKey(format, keyData, "Ed25519", KeyFormat.OID_ED25519, 32, true, extractable, keyUsages,
					d -> Curve25519.ed25519PublicFromPrivate(b -> backend.digest("SHA-512", b), d));
			case "X25519":
				importOkpKey(format, keyData, "X25519", KeyFormat.OID_X25519, 32, false, extractable, keyUsages,
					Curve25519.x25519PublicFromPrivate);
			case "Ed448":
				importOkpKey(format, keyData, "Ed448", KeyFormat.OID_ED448, 57, true, extractable, keyUsages,
					Curve448.ed448PublicFromPrivate);
			case "X448":
				importOkpKey(format, keyData, "X448", KeyFormat.OID_X448, 56, false, extractable, keyUsages,
					Curve448.x448PublicFromPrivate);
			case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024":
				importMlKemKey(format, keyData, name, extractable, keyUsages);
			case "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384":
				importHybridKemKey(format, keyData, name, extractable, keyUsages);
			case _:
				throw CryptoError.notSupported('Key import algorithm "$name" is not supported');
		}
	}

	function importHybridKemKey(format:String, keyData:Dynamic, algo:String, extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var pubAllowed = ["encapsulateBits", "encapsulateKey"];
		var privAllowed = ["decapsulateBits", "decapsulateKey"];
		return switch format {
			case "raw-public":
				var ops = filterUsages(keyUsages, pubAllowed);
				var raw = asBytes(keyData, "keyData");
				HybridKem.validatePublicKey(algo, raw);
				new CryptoKey("public", extractable, ops, algo, raw.sub(0, raw.length));
			case "raw-seed":
				var ops = filterUsages(keyUsages, privAllowed);
				if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
				var raw = asBytes(keyData, "keyData");
				if (raw.length != 32) throw CryptoError.dataError('Invalid $algo private seed length');
				new CryptoKey("private", extractable, ops, algo, raw.sub(0, 32));
			case "jwk":
				checkJwkUse(keyData, "enc");
				var kty:Null<String> = Reflect.field(keyData, "kty");
				var algField:Null<String> = Reflect.field(keyData, "alg");
				if (kty != "AKP" || algField != algo) throw CryptoError.dataError('Expected AKP/$algo JWK');
				var pubStr:Null<String> = Reflect.field(keyData, "pub");
				if (pubStr == null || !Std.isOfType(pubStr, String)) throw CryptoError.dataError('$algo JWK missing pub');
				var pub = KeyFormat.b64UrlDecode(pubStr);
				HybridKem.validatePublicKey(algo, pub);
				var privStr:Null<String> = Reflect.field(keyData, "priv");
				if (privStr != null) {
					if (!Std.isOfType(privStr, String)) throw CryptoError.dataError('$algo JWK priv must be a string');
					var seed = KeyFormat.b64UrlDecode(privStr);
					if (seed.length != 32) throw CryptoError.dataError('Invalid $algo private seed length');
					var expectedPub = HybridKem.publicFromSeed(algo, seed);
					if (!KeyFormat.constantTimeEquals(expectedPub, pub))
						throw CryptoError.dataError('$algo JWK pub does not match priv');
					var ops = filterUsages(keyUsages, privAllowed);
					if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
					new CryptoKey("private", extractable, ops, algo, seed);
				} else {
					var ops = filterUsages(keyUsages, pubAllowed);
					new CryptoKey("public", extractable, ops, algo, pub);
				}
			case _:
				throw CryptoError.notSupported('$algo does not support format "$format"');
		}
	}

	function importMlKemKey(format:String, keyData:Dynamic, algo:String, extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var pubAllowed = ["encapsulateBits", "encapsulateKey"];
		var privAllowed = ["decapsulateBits", "decapsulateKey"];
		var oid = KeyFormat.mlKemOid(algo);
		var ekLen = MlKem.ekLength(algo);
		return switch format {
			case "raw-public":
				var ops = filterUsages(keyUsages, pubAllowed);
				var raw = asBytes(keyData, "keyData");
				MlKem.validatePublicKey(algo, raw);
				new CryptoKey("public", extractable, ops, algo, raw.sub(0, raw.length));
			case "raw-seed":
				var ops = filterUsages(keyUsages, privAllowed);
				if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
				var raw = asBytes(keyData, "keyData");
				if (raw.length != 64) throw CryptoError.dataError('Invalid $algo private seed length');
				new CryptoKey("private", extractable, ops, algo, raw.sub(0, 64));
			case "spki":
				var ops = filterUsages(keyUsages, pubAllowed);
				var raw = KeyFormat.okpSpkiToPublic(oid, ekLen, asBytes(keyData, "keyData"));
				MlKem.validatePublicKey(algo, raw);
				new CryptoKey("public", extractable, ops, algo, raw);
			case "pkcs8":
				var ops = filterUsages(keyUsages, privAllowed);
				if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
				var seed = KeyFormat.mlKemPkcs8ToPrivate(oid, asBytes(keyData, "keyData"));
				new CryptoKey("private", extractable, ops, algo, seed);
			case "jwk":
				checkJwkUse(keyData, "enc");
				var kty:Null<String> = Reflect.field(keyData, "kty");
				var algField:Null<String> = Reflect.field(keyData, "alg");
				if (kty != "AKP" || algField != algo) throw CryptoError.dataError('Expected AKP/$algo JWK');
				var pubStr:Null<String> = Reflect.field(keyData, "pub");
				if (pubStr == null || !Std.isOfType(pubStr, String)) throw CryptoError.dataError('$algo JWK missing pub');
				var pub = KeyFormat.b64UrlDecode(pubStr);
				MlKem.validatePublicKey(algo, pub);
				var privStr:Null<String> = Reflect.field(keyData, "priv");
				if (privStr != null) {
					if (!Std.isOfType(privStr, String)) throw CryptoError.dataError('$algo JWK priv must be a string');
					var seed = KeyFormat.b64UrlDecode(privStr);
					if (seed.length != 64) throw CryptoError.dataError('Invalid $algo private seed length');
					var expectedPub = MlKem.publicFromSeed(algo, seed);
					if (!KeyFormat.constantTimeEquals(expectedPub, pub))
						throw CryptoError.dataError('$algo JWK pub does not match priv');
					var ops = filterUsages(keyUsages, privAllowed);
					if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
					new CryptoKey("private", extractable, ops, algo, seed);
				} else {
					var ops = filterUsages(keyUsages, pubAllowed);
					new CryptoKey("public", extractable, ops, algo, pub);
				}
			case _:
				throw CryptoError.notSupported('$algo does not support format "$format"');
		}
	}

	function importOkpKey(format:String, keyData:Dynamic, algo:String, oid:String, keyLen:Int, isSig:Bool, extractable:Bool, keyUsages:Array<String>,
			pubFromPriv:Bytes->Bytes):CryptoKey {
		var pubAllowed = isSig ? ["verify"] : [];
		var privAllowed = isSig ? ["sign"] : ["deriveKey", "deriveBits"];
		return switch format {
			case "raw" | "raw-public":
				var ops = filterUsages(keyUsages, pubAllowed);
				var raw = asBytes(keyData, "keyData");
				if (raw.length != keyLen) throw CryptoError.dataError('Invalid $algo public key length');
				new CryptoKey("public", extractable, ops, algo, raw.sub(0, keyLen));
			case "spki":
				var ops = filterUsages(keyUsages, pubAllowed);
				new CryptoKey("public", extractable, ops, algo, KeyFormat.okpSpkiToPublic(oid, keyLen, asBytes(keyData, "keyData")));
			case "pkcs8":
				var ops = filterUsages(keyUsages, privAllowed);
				if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
				new CryptoKey("private", extractable, ops, algo, KeyFormat.okpPkcs8ToPrivate(oid, keyLen, asBytes(keyData, "keyData")));
			case "jwk":
				checkJwkUse(keyData, isSig ? "sig" : "enc");
				if (isSig) {
					var algField:Dynamic = Reflect.field(keyData, "alg");
					if (algField != null && algField != algo && algField != "EdDSA")
						throw CryptoError.dataError('Invalid $algo JWK alg "$algField"');
				}
				var kty:Null<String> = Reflect.field(keyData, "kty");
				var crv:Null<String> = Reflect.field(keyData, "crv");
				if (kty != "OKP" || crv != algo) throw CryptoError.dataError('Expected OKP/$algo JWK');
				var xStr:Null<String> = Reflect.field(keyData, "x");
				if (xStr == null || !Std.isOfType(xStr, String)) throw CryptoError.dataError('$algo JWK missing x');
				var x = KeyFormat.b64UrlDecode(xStr);
				if (x.length != keyLen) throw CryptoError.dataError('Invalid $algo public key length');
				var dStr:Null<String> = Reflect.field(keyData, "d");
				if (dStr != null) {
					if (!Std.isOfType(dStr, String)) throw CryptoError.dataError('$algo JWK d must be a string');
					var d = KeyFormat.b64UrlDecode(dStr);
					if (d.length != keyLen) throw CryptoError.dataError('Invalid $algo private key length');
					var expectedPub = pubFromPriv(d);
					if (!KeyFormat.constantTimeEquals(expectedPub, x))
						throw CryptoError.dataError('$algo JWK x does not match private key d');
					var ops = filterUsages(keyUsages, privAllowed);
					if (ops.length == 0) throw CryptoError.syntaxError('Private key usages cannot be empty for $algo');
					new CryptoKey("private", extractable, ops, algo, d);
				} else {
					var ops = filterUsages(keyUsages, pubAllowed);
					new CryptoKey("public", extractable, ops, algo, x);
				}
			case _:
				throw CryptoError.notSupported('$algo does not support format "$format"');
		}
	}

	static function supportsExport(algoName:String):Bool
		return algoName != "PBKDF2" && algoName != "HKDF";

	@:webbind.promise @:webbind.arrayBuffer
	public function exportKey(format:String, key:CryptoKey):Dynamic {
		// W3C WebCrypto exportKey step 6 (NotSupportedError) precedes step 7 (InvalidAccessError).
		if (!supportsExport(key.algoName)) throw CryptoError.notSupported('Export is not supported for ${key.algoName}');
		if (format != "raw" && format != "raw-secret" && format != "raw-public" && format != "raw-seed" && format != "spki" && format != "pkcs8" && format != "jwk")
			throw CryptoError.notSupported('Unsupported export format: "$format"');
		if (!key.extractable) throw CryptoError.invalidAccess("Key is not extractable");
		var raw = requireRaw(key);
		return switch format {
			case "raw":
				switch key.algoName {
					case "HMAC" | "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB" | "ChaCha20-Poly1305" | "KMAC128" | "KMAC256":
						raw.sub(0, raw.length);
					case "ECDSA" | "ECDH" | "Ed25519" | "X25519" | "Ed448" | "X448":
						if (key.type != "public") throw CryptoError.invalidAccess("Raw export is only supported for public asymmetric keys");
						raw.sub(0, raw.length);
					case _:
						throw CryptoError.notSupported('Format "raw" is not supported for ${key.algoName}');
				}
			case "raw-secret":
				switch key.algoName {
					case "HMAC" | "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB" | "ChaCha20-Poly1305" | "KMAC128" | "KMAC256":
						raw.sub(0, raw.length);
					case _:
						throw CryptoError.notSupported('Format "raw-secret" is not supported for ${key.algoName}');
				}
			case "raw-public":
				switch key.algoName {
					case "ECDSA" | "ECDH" | "Ed25519" | "X25519" | "Ed448" | "X448" | "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-P256" |
						"MLKEM768-X25519" | "MLKEM1024-P384":
						if (key.type != "public") throw CryptoError.invalidAccess("Raw-public export is only supported for public asymmetric keys");
						raw.sub(0, raw.length);
					case _:
						throw CryptoError.notSupported('Format "raw-public" is not supported for ${key.algoName}');
				}
			case "raw-seed":
				switch key.algoName {
					case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384":
						if (key.type != "private") throw CryptoError.invalidAccess('Format "raw-seed" requires a private key');
						raw.sub(0, raw.length);
					case _:
						throw CryptoError.notSupported('Format "raw-seed" is not supported for ${key.algoName}');
				}
			case "spki":
				if (key.type != "public") throw CryptoError.invalidAccess('Format "spki" requires a public key');
				switch key.algoName {
					case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP": KeyFormat.rsaPublicToSpki(raw);
					case "ECDSA" | "ECDH": KeyFormat.ecPublicToSpki(requireCurve(key), raw);
					case "Ed25519": KeyFormat.okpPublicToSpki(KeyFormat.OID_ED25519, 32, raw);
					case "X25519": KeyFormat.okpPublicToSpki(KeyFormat.OID_X25519, 32, raw);
					case "Ed448": KeyFormat.okpPublicToSpki(KeyFormat.OID_ED448, 57, raw);
					case "X448": KeyFormat.okpPublicToSpki(KeyFormat.OID_X448, 56, raw);
					case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024":
						KeyFormat.okpPublicToSpki(KeyFormat.mlKemOid(key.algoName), MlKem.ekLength(key.algoName), raw);
					case _: throw CryptoError.notSupported('Format "spki" is not supported for ${key.algoName}');
				}
			case "pkcs8":
				if (key.type != "private") throw CryptoError.invalidAccess('Format "pkcs8" requires a private key');
				switch key.algoName {
					case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP": KeyFormat.rsaPrivateToPkcs8(raw);
					case "ECDSA" | "ECDH": KeyFormat.ecPrivateToPkcs8(requireCurve(key), raw);
					case "Ed25519": KeyFormat.okpPrivateToPkcs8(KeyFormat.OID_ED25519, 32, raw);
					case "X25519": KeyFormat.okpPrivateToPkcs8(KeyFormat.OID_X25519, 32, raw);
					case "Ed448": KeyFormat.okpPrivateToPkcs8(KeyFormat.OID_ED448, 57, raw);
					case "X448": KeyFormat.okpPrivateToPkcs8(KeyFormat.OID_X448, 56, raw);
					case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024":
						KeyFormat.mlKemPrivateToPkcs8(KeyFormat.mlKemOid(key.algoName), raw);
					case _: throw CryptoError.notSupported('Format "pkcs8" is not supported for ${key.algoName}');
				}
			case "jwk":
				switch key.algoName {
					case "HMAC" | "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB" | "ChaCha20-Poly1305" | "KMAC128" | "KMAC256":
						KeyFormat.octToJwk(raw, key.algoName, key.hashName, key.extractable, key.usages);
					case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
						if (key.type == "public") KeyFormat.rsaPublicToJwk(raw, key.algoName, requireHash(key), key.extractable, key.usages)
						else KeyFormat.rsaPrivateToJwk(raw, key.algoName, requireHash(key), key.extractable, key.usages);
					case "ECDSA" | "ECDH":
						if (key.type == "public") KeyFormat.ecPublicToJwk(requireCurve(key), raw, key.extractable, key.usages)
						else KeyFormat.ecPrivateToJwk(requireCurve(key), raw, key.extractable, key.usages);
					case "Ed25519":
						if (key.type == "public") {
							kty: "OKP",
							crv: "Ed25519",
							alg: "Ed25519",
							x: KeyFormat.b64UrlEncode(raw),
							ext: key.extractable,
							key_ops: key.usages.copy()
						} else {
							var pub = Curve25519.ed25519PublicFromPrivate(b -> backend.digest("SHA-512", b), raw);
							{
								kty: "OKP",
								crv: "Ed25519",
								alg: "Ed25519",
								x: KeyFormat.b64UrlEncode(pub),
								d: KeyFormat.b64UrlEncode(raw),
								ext: key.extractable,
								key_ops: key.usages.copy()
							}
						}
					case "X25519":
						if (key.type == "public") {
							kty: "OKP",
							crv: "X25519",
							x: KeyFormat.b64UrlEncode(raw),
							ext: key.extractable,
							key_ops: key.usages.copy()
						} else {
							var pub = Curve25519.x25519PublicFromPrivate(raw);
							{
								kty: "OKP",
								crv: "X25519",
								x: KeyFormat.b64UrlEncode(pub),
								d: KeyFormat.b64UrlEncode(raw),
								ext: key.extractable,
								key_ops: key.usages.copy()
							}
						}
					case "Ed448":
						if (key.type == "public") {
							kty: "OKP",
							crv: "Ed448",
							alg: "Ed448",
							x: KeyFormat.b64UrlEncode(raw),
							ext: key.extractable,
							key_ops: key.usages.copy()
						} else {
							var pub = Curve448.ed448PublicFromPrivate(raw);
							{
								kty: "OKP",
								crv: "Ed448",
								alg: "Ed448",
								x: KeyFormat.b64UrlEncode(pub),
								d: KeyFormat.b64UrlEncode(raw),
								ext: key.extractable,
								key_ops: key.usages.copy()
							}
						}
					case "X448":
						if (key.type == "public") {
							kty: "OKP",
							crv: "X448",
							x: KeyFormat.b64UrlEncode(raw),
							ext: key.extractable,
							key_ops: key.usages.copy()
						} else {
							var pub = Curve448.x448PublicFromPrivate(raw);
							{
								kty: "OKP",
								crv: "X448",
								x: KeyFormat.b64UrlEncode(pub),
								d: KeyFormat.b64UrlEncode(raw),
								ext: key.extractable,
								key_ops: key.usages.copy()
							}
						}
					case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024":
						if (key.type == "public") {
							kty: "AKP",
							alg: key.algoName,
							pub: KeyFormat.b64UrlEncode(raw),
							ext: key.extractable,
							key_ops: key.usages.copy()
						} else {
							var pub = MlKem.publicFromSeed(key.algoName, raw);
							{
								kty: "AKP",
								alg: key.algoName,
								pub: KeyFormat.b64UrlEncode(pub),
								priv: KeyFormat.b64UrlEncode(raw),
								ext: key.extractable,
								key_ops: key.usages.copy()
							}
						}
					case "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384":
						if (key.type == "public") {
							kty: "AKP",
							alg: key.algoName,
							pub: KeyFormat.b64UrlEncode(raw),
							ext: key.extractable,
							key_ops: key.usages.copy()
						} else {
							var pub = HybridKem.publicFromSeed(key.algoName, raw);
							{
								kty: "AKP",
								alg: key.algoName,
								pub: KeyFormat.b64UrlEncode(pub),
								priv: KeyFormat.b64UrlEncode(raw),
								ext: key.extractable,
								key_ops: key.usages.copy()
							}
						}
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
		var bits:Null<Int> = switch targetName {
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB":
				var l = requireEnforceUint16(derivedKeyType, "length");
				checkAesBits(l);
				l;
			case "ChaCha20-Poly1305":
				256;
			case "HMAC":
				var hash = normalizeHash(Reflect.field(derivedKeyType, "hash"));
				var l = optionalEnforceUint32(derivedKeyType, "length", KeyFormat.hashBlockBits(hash));
				if (l <= 0) throw CryptoError.operationError("HMAC key length must be positive");
				l;
			case "KMAC128" | "KMAC256":
				var defBits = targetName == "KMAC128" ? 128 : 256;
				var l = optionalEnforceUint32(derivedKeyType, "length", defBits);
				if (l <= 0) throw CryptoError.operationError('$targetName key length must be positive');
				l;
			case "HKDF" | "PBKDF2":
				null;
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
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var salt = requireBytes(algorithm, "salt");
				var iterations = requireEnforceUint32(algorithm, "iterations");
				if (length == null || length < 0 || length % 8 != 0) throw CryptoError.operationError("PBKDF2 length must be a non-negative multiple of 8");
				if (iterations <= 0) throw CryptoError.operationError("PBKDF2 iterations must be positive");
				backend.pbkdf2(hash, raw, salt, iterations, length >> 3);
			case "HKDF":
				var hash = normalizeHash(Reflect.field(algorithm, "hash"));
				var salt = requireBytes(algorithm, "salt");
				var info = requireBytes(algorithm, "info");
				if (length == null || length < 0 || length % 8 != 0) throw CryptoError.operationError("HKDF length must be a non-negative multiple of 8");
				backend.hkdf(hash, raw, salt, info, length >> 3);
			case "ECDH":
				var pubDyn:Dynamic = Reflect.field(algorithm, "public");
				if (!Std.isOfType(pubDyn, CryptoKey)) throw CryptoError.typeError("ECDH requires a public CryptoKey");
				if (baseKey.type != "private") throw CryptoError.invalidAccess("ECDH baseKey must be a private key");
				var pubKey:CryptoKey = cast pubDyn;
				if (pubKey.type != "public" || pubKey.algoName != "ECDH") throw CryptoError.invalidAccess("ECDH public parameter must be an ECDH public key");
				var curve = requireCurve(baseKey);
				if (pubKey.namedCurve != curve) throw CryptoError.invalidAccess("ECDH key curves do not match");
				var secret = backend.ecdhDerive(curve, raw, requireRaw(pubKey));
				truncateDerivedBits(secret, length);
			case "X25519":
				var pubDyn:Dynamic = Reflect.field(algorithm, "public");
				if (!Std.isOfType(pubDyn, CryptoKey)) throw CryptoError.typeError("X25519 requires a public CryptoKey");
				if (baseKey.type != "private") throw CryptoError.invalidAccess("X25519 baseKey must be a private key");
				var pubKey:CryptoKey = cast pubDyn;
				if (pubKey.type != "public" || pubKey.algoName != "X25519") throw CryptoError.invalidAccess("X25519 public parameter must be an X25519 public key");
				var secret = Curve25519.x25519Derive(raw, requireRaw(pubKey));
				truncateDerivedBits(secret, length);
			case "X448":
				var pubDyn:Dynamic = Reflect.field(algorithm, "public");
				if (!Std.isOfType(pubDyn, CryptoKey)) throw CryptoError.typeError("X448 requires a public CryptoKey");
				if (baseKey.type != "private") throw CryptoError.invalidAccess("X448 baseKey must be a private key");
				var pubKey:CryptoKey = cast pubDyn;
				if (pubKey.type != "public" || pubKey.algoName != "X448") throw CryptoError.invalidAccess("X448 public parameter must be an X448 public key");
				var secret = Curve448.x448Derive(raw, requireRaw(pubKey));
				truncateDerivedBits(secret, length);
			case _:
				throw CryptoError.notSupported('Key derivation algorithm "$name" is not supported');
		}
	}

	static function truncateDerivedBits(secret:Bytes, length:Null<Int>):Bytes {
		if (length == null) return secret;
		if (length < 0 || length > secret.length * 8) throw CryptoError.operationError("Derived length out of range");
		if (length == 0) return Bytes.alloc(0);
		var byteLen = (length + 7) >> 3;
		var out = secret.sub(0, byteLen);
		var rem = length & 7;
		if (rem != 0) out.set(byteLen - 1, out.get(byteLen - 1) & (0xff << (8 - rem)));
		return out;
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

	// ---- Encapsulate / Decapsulate (KEM) ----

	@:webbind.promise
	public function encapsulateBits(encapsulationAlgorithm:Dynamic, encapsulationKey:CryptoKey):{ciphertext:Bytes, sharedKey:Bytes} {
		var name = normalizeAlgoName(encapsulationAlgorithm);
		if (!encapsulationKey.hasUsage("encapsulateBits")) throw CryptoError.invalidAccess("Key does not allow 'encapsulateBits'");
		if (encapsulationKey.type != "public" || encapsulationKey.algoName != name)
			throw CryptoError.invalidAccess('Key algorithm "${encapsulationKey.algoName}" does not match "$name"');
		return encapsulateRaw(name, requireRaw(encapsulationKey));
	}

	@:webbind.promise
	public function encapsulateKey(encapsulationAlgorithm:Dynamic, encapsulationKey:CryptoKey, sharedKeyAlgorithm:Dynamic, extractable:Bool,
			keyUsages:Array<String>):{ciphertext:Bytes, sharedKey:CryptoKey} {
		var name = normalizeAlgoName(encapsulationAlgorithm);
		if (!encapsulationKey.hasUsage("encapsulateKey")) throw CryptoError.invalidAccess("Key does not allow 'encapsulateKey'");
		if (encapsulationKey.type != "public" || encapsulationKey.algoName != name)
			throw CryptoError.invalidAccess('Key algorithm "${encapsulationKey.algoName}" does not match "$name"');
		var enc = encapsulateRaw(name, requireRaw(encapsulationKey));
		var key = importEncapsulatedKey(enc.sharedKey, sharedKeyAlgorithm, extractable, keyUsages);
		return {ciphertext: enc.ciphertext, sharedKey: key};
	}

	@:webbind.promise @:webbind.arrayBuffer
	public function decapsulateBits(decapsulationAlgorithm:Dynamic, decapsulationKey:CryptoKey, ciphertext:Bytes):Bytes {
		var name = normalizeAlgoName(decapsulationAlgorithm);
		if (!decapsulationKey.hasUsage("decapsulateBits")) throw CryptoError.invalidAccess("Key does not allow 'decapsulateBits'");
		if (decapsulationKey.type != "private" || decapsulationKey.algoName != name)
			throw CryptoError.invalidAccess('Key algorithm "${decapsulationKey.algoName}" does not match "$name"');
		return decapsulateRaw(name, requireRaw(decapsulationKey), ciphertext);
	}

	@:webbind.promise
	public function decapsulateKey(decapsulationAlgorithm:Dynamic, decapsulationKey:CryptoKey, ciphertext:Bytes, sharedKeyAlgorithm:Dynamic,
			extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var name = normalizeAlgoName(decapsulationAlgorithm);
		if (!decapsulationKey.hasUsage("decapsulateKey")) throw CryptoError.invalidAccess("Key does not allow 'decapsulateKey'");
		if (decapsulationKey.type != "private" || decapsulationKey.algoName != name)
			throw CryptoError.invalidAccess('Key algorithm "${decapsulationKey.algoName}" does not match "$name"');
		var secret = decapsulateRaw(name, requireRaw(decapsulationKey), ciphertext);
		return importEncapsulatedKey(secret, sharedKeyAlgorithm, extractable, keyUsages);
	}

	function encapsulateRaw(name:String, pubRaw:Bytes):{ciphertext:Bytes, sharedKey:Bytes} {
		return switch name {
			case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024": MlKem.encapsulate(name, pubRaw);
			case "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384": HybridKem.encapsulate(name, pubRaw, backend);
			case _: throw CryptoError.notSupported('Encapsulation algorithm "$name" is not supported');
		}
	}

	function decapsulateRaw(name:String, privRaw:Bytes, ciphertext:Bytes):Bytes {
		return switch name {
			case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024": MlKem.decapsulate(name, privRaw, ciphertext);
			case "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384": HybridKem.decapsulate(name, privRaw, ciphertext, backend);
			case _: throw CryptoError.notSupported('Decapsulation algorithm "$name" is not supported');
		}
	}

	function importEncapsulatedKey(secret:Bytes, sharedKeyAlgorithm:Dynamic, extractable:Bool, keyUsages:Array<String>):CryptoKey {
		var targetName = normalizeAlgoName(sharedKeyAlgorithm);
		if (!Std.isOfType(sharedKeyAlgorithm, String) && Reflect.field(sharedKeyAlgorithm, "length") != null) {
			switch targetName {
				case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB":
					var l = requireEnforceUint16(sharedKeyAlgorithm, "length");
					if (l != secret.length * 8) throw CryptoError.dataError('Shared key length $l does not match ${secret.length * 8} bits');
				case _:
			}
		}
		return importKey("raw-secret", secret, sharedKeyAlgorithm, extractable, keyUsages);
	}

	// ---- Get Public Key ----

	@:webbind.promise
	public function getPublicKey(key:CryptoKey, keyUsages:Array<String>):CryptoKey {
		var name = key.algoName;
		var allowed:Array<String> = switch name {
			case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "ECDSA" | "Ed25519" | "Ed448": ["verify"];
			case "RSA-OAEP": ["encrypt", "wrapKey"];
			case "ECDH" | "X25519" | "X448": [];
			case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384":
				["encapsulateBits", "encapsulateKey"];
			case _: throw CryptoError.notSupported('getPublicKey is not supported for "$name"');
		};
		if (key.type != "private") throw CryptoError.invalidAccess("getPublicKey requires a private key");
		var ops = filterUsages(keyUsages, allowed);
		var raw = requireRaw(key);
		var pubRaw:Bytes = switch name {
			case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
				KeyFormat.rsaPrivateToPublic(raw);
			case "ECDSA" | "ECDH":
				var coord = KeyFormat.curveCoordBytes(requireCurve(key));
				raw.sub(0, 1 + 2 * coord);
			case "Ed25519":
				Curve25519.ed25519PublicFromPrivate(b -> backend.digest("SHA-512", b), raw);
			case "X25519":
				Curve25519.x25519PublicFromPrivate(raw);
			case "Ed448":
				Curve448.ed448PublicFromPrivate(raw);
			case "X448":
				Curve448.x448PublicFromPrivate(raw);
			case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024":
				MlKem.publicFromSeed(name, raw);
			case "MLKEM768-P256" | "MLKEM768-X25519" | "MLKEM1024-P384":
				HybridKem.publicFromSeed(name, raw);
			case _:
				throw CryptoError.notSupported('getPublicKey is not supported for "$name"');
		};
		return new CryptoKey("public", true, ops, name, pubRaw, key.hashName, key.namedCurve, key.keyLength, key.publicExponent);
	}

	// ---- Feature Detection (SubtleCrypto.supports) ----

	public static function supports(operation:String, algorithm:Dynamic, ?additional:Dynamic):Bool {
		try {
			var name = normalizeAlgoName(algorithm);
			var avail = CryptoBackends.current().available();
			return switch operation {
				case "digest":
					switch name {
						case "SHA-1" | "SHA-256" | "SHA-384" | "SHA-512": avail;
						case "SHA3-256" | "SHA3-384" | "SHA3-512": true;
						case "cSHAKE128" | "cSHAKE256":
							if (!Std.isOfType(algorithm, String)) {
								requireEnforceUint32(algorithm, "outputLength");
								optionalBytes(algorithm, "functionName");
								optionalBytes(algorithm, "customization");
							}
							true;
						case _: false;
					}
				case "encrypt" | "decrypt":
					switch name {
						case "AES-CBC":
							if (!avail) return false;
							var iv = requireBytes(algorithm, "iv");
							iv.length == 16;
						case "AES-CTR":
							if (!avail) return false;
							var counter = requireBytes(algorithm, "counter");
							var len = requireInt(algorithm, "length");
							counter.length == 16 && len >= 1 && len <= 128;
						case "AES-GCM":
							if (!avail) return false;
							var iv = requireBytes(algorithm, "iv");
							var tagLen = optionalInt(algorithm, "tagLength", 128);
							checkGcmTagLength(tagLen);
							iv.length > 0;
						case "AES-OCB":
							if (!avail) return false;
							var iv = requireBytes(algorithm, "iv");
							var tagLen = optionalInt(algorithm, "tagLength", 128);
							checkOcbTagLength(tagLen);
							iv.length >= 1 && iv.length <= 15;
						case "ChaCha20-Poly1305":
							var iv = requireBytes(algorithm, "iv");
							var tagLen = optionalInt(algorithm, "tagLength", 128);
							iv.length == 12 && tagLen == 128;
						case "RSA-OAEP":
							if (!avail) return false;
							if (!Std.isOfType(algorithm, String)) optionalBytes(algorithm, "label");
							true;
						case _: false;
					}
				case "sign" | "verify":
					switch name {
						case "HMAC" | "RSASSA-PKCS1-v1_5": avail;
						case "Ed25519": true;
						case "Ed448":
							if (!Std.isOfType(algorithm, String)) {
								var ctx = optionalBytes(algorithm, "context");
								if (ctx != null && ctx.length > 255) return false;
							}
							true;
						case "RSA-PSS":
							if (!avail) return false;
							var saltLen = requireInt(algorithm, "saltLength");
							saltLen >= 0;
						case "ECDSA":
							if (!avail) return false;
							normalizeHash(Reflect.field(algorithm, "hash"));
							true;
						case "KMAC128" | "KMAC256":
							requireEnforceUint32(algorithm, "outputLength");
							optionalBytes(algorithm, "customization");
							true;
						case _: false;
					}
				case "generateKey":
					switch name {
						case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB":
							if (!avail) return false;
							var l = requireEnforceUint16(algorithm, "length");
							checkAesBits(l);
							true;
						case "ChaCha20-Poly1305": true;
						case "HMAC":
							if (!avail) return false;
							var h = normalizeHash(Reflect.field(algorithm, "hash"));
							var l = optionalEnforceUint32(algorithm, "length", KeyFormat.hashBlockBits(h));
							l > 0;
						case "KMAC128" | "KMAC256":
							var defBits = name == "KMAC128" ? 128 : 256;
							var l = optionalEnforceUint32(algorithm, "length", defBits);
							l > 0;
						case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
							if (!avail) return false;
							var modulusLength = requireEnforceUint32(algorithm, "modulusLength");
							var pubExp = requireBytes(algorithm, "publicExponent");
							normalizeHash(Reflect.field(algorithm, "hash"));
							checkRsaGenParams(modulusLength, pubExp);
							true;
						case "ECDSA" | "ECDH":
							if (!avail) return false;
							normalizeCurve(Reflect.field(algorithm, "namedCurve"));
							true;
						case "Ed25519" | "X25519" | "Ed448" | "X448" | "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-X25519": true;
						case "MLKEM768-P256" | "MLKEM1024-P384": avail;
						case _: false;
					}
				case "importKey":
					switch name {
						case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB" | "HKDF" | "PBKDF2" | "MLKEM768-P256" | "MLKEM1024-P384": avail;
						case "ChaCha20-Poly1305" | "Ed25519" | "X25519" | "Ed448" | "X448" | "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-X25519": true;
						case "HMAC":
							if (!avail) return false;
							normalizeHash(Reflect.field(algorithm, "hash"));
							if (!Std.isOfType(algorithm, String) && Reflect.field(algorithm, "length") != null) {
								var l = requireEnforceUint32(algorithm, "length");
								if (l <= 0) return false;
							}
							true;
						case "KMAC128" | "KMAC256":
							if (!Std.isOfType(algorithm, String) && Reflect.field(algorithm, "length") != null) {
								requireEnforceUint32(algorithm, "length");
							}
							true;
						case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
							if (!avail) return false;
							normalizeHash(Reflect.field(algorithm, "hash"));
							true;
						case "ECDSA" | "ECDH":
							if (!avail) return false;
							normalizeCurve(Reflect.field(algorithm, "namedCurve"));
							true;
						case _: false;
					}
				case "exportKey":
					switch name {
						case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB" | "HMAC" | "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP" | "ECDSA" | "ECDH" |
							"MLKEM768-P256" | "MLKEM1024-P384": avail;
						case "ChaCha20-Poly1305" | "KMAC128" | "KMAC256" | "Ed25519" | "X25519" | "Ed448" | "X448" | "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" |
							"MLKEM768-X25519": true;
						case _: false;
					}
				case "getPublicKey":
					switch name {
						case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP" | "ECDSA" | "ECDH" | "MLKEM768-P256" | "MLKEM1024-P384": avail;
						case "Ed25519" | "X25519" | "Ed448" | "X448" | "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-X25519": true;
						case _: false;
					}
				case "encapsulateBits" | "decapsulateBits":
					switch name {
						case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-X25519": true;
						case "MLKEM768-P256" | "MLKEM1024-P384": avail;
						case _: false;
					}
				case "encapsulateKey" | "decapsulateKey":
					var kemOk = switch name {
						case "ML-KEM-512" | "ML-KEM-768" | "ML-KEM-1024" | "MLKEM768-X25519": true;
						case "MLKEM768-P256" | "MLKEM1024-P384": avail;
						case _: false;
					};
					if (!kemOk || additional == null) return false;
					supportsRawSecretImport(additional, 256, avail);
				case "deriveBits":
					switch name {
						case "HKDF":
							if (!avail || additional == null) return false;
							var h = normalizeHash(Reflect.field(algorithm, "hash"));
							requireBytes(algorithm, "salt");
							requireBytes(algorithm, "info");
							var bits = enforceRange(additional, "length", 4294967295.0);
							bits >= 0 && bits % 8 == 0 && (bits >> 3) <= 255 * KeyFormat.hashLength(h);
						case "PBKDF2":
							if (!avail || additional == null) return false;
							normalizeHash(Reflect.field(algorithm, "hash"));
							requireBytes(algorithm, "salt");
							var iters = requireEnforceUint32(algorithm, "iterations");
							var bits = enforceRange(additional, "length", 4294967295.0);
							iters > 0 && bits >= 0 && bits % 8 == 0;
						case "ECDH":
							if (!avail) return false;
							var pubDyn:Dynamic = Reflect.field(algorithm, "public");
							if (!Std.isOfType(pubDyn, CryptoKey)) return false;
							var pubKey:CryptoKey = cast pubDyn;
							if (pubKey.type != "public" || pubKey.algoName != "ECDH") return false;
							var curve = requireCurve(pubKey);
							var maxBits = KeyFormat.curveCoordBytes(curve) * 8;
							if (additional == null) return true;
							var bits = enforceRange(additional, "length", 4294967295.0);
							bits >= 0 && bits <= maxBits;
						case "X25519":
							var pubDyn:Dynamic = Reflect.field(algorithm, "public");
							if (!Std.isOfType(pubDyn, CryptoKey)) return false;
							var pubKey:CryptoKey = cast pubDyn;
							if (pubKey.type != "public" || pubKey.algoName != "X25519") return false;
							if (additional == null) return true;
							var bits = enforceRange(additional, "length", 4294967295.0);
							bits >= 0 && bits <= 256;
						case "X448":
							var pubDyn:Dynamic = Reflect.field(algorithm, "public");
							if (!Std.isOfType(pubDyn, CryptoKey)) return false;
							var pubKey:CryptoKey = cast pubDyn;
							if (pubKey.type != "public" || pubKey.algoName != "X448") return false;
							if (additional == null) return true;
							var bits = enforceRange(additional, "length", 4294967295.0);
							bits >= 0 && bits <= 448;
						case _: false;
					}
				case "deriveKey":
					if (additional == null) return false;
					var targetName = normalizeAlgoName(additional);
					var derivedBits:Null<Int> = switch targetName {
						case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB":
							if (!avail) return false;
							var l = requireEnforceUint16(additional, "length");
							checkAesBits(l);
							l;
						case "ChaCha20-Poly1305": 256;
						case "HMAC":
							if (!avail) return false;
							var h = normalizeHash(Reflect.field(additional, "hash"));
							var l = optionalEnforceUint32(additional, "length", KeyFormat.hashBlockBits(h));
							if (l <= 0) return false;
							l;
						case "KMAC128" | "KMAC256":
							var defBits = targetName == "KMAC128" ? 128 : 256;
							var l = optionalEnforceUint32(additional, "length", defBits);
							if (l <= 0) return false;
							l;
						case "HKDF" | "PBKDF2":
							if (!avail) return false;
							null;
						case _: return false;
					};
					supports("deriveBits", algorithm, derivedBits);
				case "wrapKey":
					var wrapOk = (name == "AES-KW" && avail) || supports("encrypt", algorithm);
					wrapOk && additional != null && supports("exportKey", additional);
				case "unwrapKey":
					var unwrapOk = (name == "AES-KW" && avail) || supports("decrypt", algorithm);
					unwrapOk && additional != null && supports("importKey", additional);
				case _: false;
			}
		} catch (_:Dynamic) {
			return false;
		}
	}

	static function supportsRawSecretImport(additional:Dynamic, expectedBits:Int, avail:Bool):Bool {
		var targetName = normalizeAlgoName(additional);
		return switch targetName {
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB":
				if (!avail) return false;
				if (!Std.isOfType(additional, String) && Reflect.field(additional, "length") != null) {
					var l = requireEnforceUint16(additional, "length");
					if (l != expectedBits) return false;
				}
				true;
			case "ChaCha20-Poly1305":
				expectedBits == 256;
			case "HMAC":
				if (!avail) return false;
				normalizeHash(Reflect.field(additional, "hash"));
				if (!Std.isOfType(additional, String) && Reflect.field(additional, "length") != null) {
					var l = requireEnforceUint32(additional, "length");
					if (l != expectedBits) return false;
				}
				true;
			case "KMAC128" | "KMAC256":
				if (!Std.isOfType(additional, String) && Reflect.field(additional, "length") != null) {
					var l = requireEnforceUint32(additional, "length");
					if (l != expectedBits) return false;
				}
				true;
			case "HKDF" | "PBKDF2":
				avail;
			case _:
				false;
		}
	}

	// ---- Normalization & Validation helpers ----

	static function normalizeAlgoName(alg:Dynamic):String {
		if (alg == null) throw CryptoError.typeError("Missing algorithm");
		var raw:Dynamic = Std.isOfType(alg, String) ? alg : Reflect.field(alg, "name");
		if (raw == null) throw CryptoError.typeError("Missing algorithm name");
		var s:String = Std.isOfType(raw, String) ? (cast raw : String) : Std.string(raw);
		return switch s.toUpperCase() {
			case "SHA-1": "SHA-1";
			case "SHA-256": "SHA-256";
			case "SHA-384": "SHA-384";
			case "SHA-512": "SHA-512";
			case "SHA3-256": "SHA3-256";
			case "SHA3-384": "SHA3-384";
			case "SHA3-512": "SHA3-512";
			case "CSHAKE128": "cSHAKE128";
			case "CSHAKE256": "cSHAKE256";
			case "HMAC": "HMAC";
			case "KMAC128": "KMAC128";
			case "KMAC256": "KMAC256";
			case "AES-GCM": "AES-GCM";
			case "AES-CBC": "AES-CBC";
			case "AES-CTR": "AES-CTR";
			case "AES-KW": "AES-KW";
			case "AES-OCB": "AES-OCB";
			case "CHACHA20-POLY1305": "ChaCha20-Poly1305";
			case "PBKDF2": "PBKDF2";
			case "HKDF": "HKDF";
			case "RSASSA-PKCS1-V1_5": "RSASSA-PKCS1-v1_5";
			case "RSA-PSS": "RSA-PSS";
			case "RSA-OAEP": "RSA-OAEP";
			case "ECDSA": "ECDSA";
			case "ECDH": "ECDH";
			case "ED25519": "Ed25519";
			case "X25519": "X25519";
			case "ED448": "Ed448";
			case "X448": "X448";
			case "ML-KEM-512": "ML-KEM-512";
			case "ML-KEM-768": "ML-KEM-768";
			case "ML-KEM-1024": "ML-KEM-1024";
			case "MLKEM768-P256": "MLKEM768-P256";
			case "MLKEM768-X25519": "MLKEM768-X25519";
			case "MLKEM1024-P384": "MLKEM1024-P384";
			case _: throw CryptoError.notSupported('Unrecognized algorithm name: "$s"');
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

	static function checkRsaGenParams(modulusLength:Int, pubExp:Bytes):Void {
		if (modulusLength < 256 || modulusLength % 8 != 0) throw CryptoError.operationError('Invalid RSA modulusLength: $modulusLength');
		var s = 0;
		while (s < pubExp.length && pubExp.get(s) == 0) s++;
		var eLen = pubExp.length - s;
		if (eLen == 0) throw CryptoError.operationError("RSA publicExponent must not be zero");
		if (pubExp.get(pubExp.length - 1) & 1 == 0) throw CryptoError.operationError("RSA publicExponent must be odd");
		if (eLen == 1 && pubExp.get(s) < 3) throw CryptoError.operationError("RSA publicExponent must be at least 3");
		// Apple Security.framework only generates e=65537; W3C spec requires OperationError for unsupported exponents
		if (eLen != 3 || pubExp.get(s) != 1 || pubExp.get(s + 1) != 0 || pubExp.get(s + 2) != 1)
			throw CryptoError.operationError("Unsupported RSA publicExponent (only 65537 is supported)");
	}

	function rsaGenerateChecked(modulusLength:Int, pubExp:Bytes):CryptoBackend.RawKeyPair {
		try {
			return backend.rsaGenerate(modulusLength, pubExp);
		} catch (e:CryptoError) {
			if (e.name == "NotSupportedError" && backend.available()) throw CryptoError.operationError(e.message);
			throw e;
		}
	}

	static function checkGcmTagLength(bits:Int):Void {
		switch bits {
			case 32 | 64 | 96 | 104 | 112 | 120 | 128:
			case _: throw CryptoError.operationError('Invalid AES-GCM tagLength: $bits');
		}
	}

	static function checkOcbTagLength(bits:Int):Void {
		if (bits != 64 && bits != 96 && bits != 128) throw CryptoError.operationError('Invalid AES-OCB tagLength: $bits');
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
		if (keyOps != null) {
			if (!Std.isOfType(keyOps, Array)) throw CryptoError.dataError("JWK key_ops must be an array");
			var arr:Array<Dynamic> = cast keyOps;
			var seen = new Map<String, Bool>();
			for (op in arr) {
				if (!Std.isOfType(op, String)) throw CryptoError.dataError("JWK key_ops entry must be a string");
				var s:String = cast op;
				if (seen.exists(s)) throw CryptoError.dataError('Duplicate JWK key_ops value "$s"');
				seen.set(s, true);
			}
			for (u in usages) if (!seen.exists(u)) throw CryptoError.dataError('Requested usage "$u" is not permitted by JWK key_ops');
		}
	}

	static function checkJwkUse(jwk:Dynamic, expected:String):Void {
		var use:Dynamic = Reflect.field(jwk, "use");
		if (use != null && use != expected) throw CryptoError.dataError('JWK use "$use" does not match "$expected"');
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
		throw CryptoError.typeError('Missing binary field "$field"');
	}

	static function optionalBytes(obj:Dynamic, field:String):Null<Bytes> {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (v == null) return null;
		if (Std.isOfType(v, Bytes)) return cast v;
		throw CryptoError.typeError('Field "$field" must be binary data');
	}

	static function enforceRange(v:Dynamic, field:String, maxVal:Float):Int {
		if (v == null || (!Std.isOfType(v, Int) && !Std.isOfType(v, Float))) throw CryptoError.typeError('Missing numeric field "$field"');
		var f:Float = (v : Float);
		if (Math.isNaN(f) || !Math.isFinite(f)) throw CryptoError.typeError('Field "$field" must be finite');
		var trunc = f >= 0 ? Math.ffloor(f) : Math.fceil(f);
		if (trunc < 0 || trunc > maxVal) throw CryptoError.typeError('Field "$field" out of range');
		return Std.int(trunc);
	}

	static function requireEnforceUint16(obj:Dynamic, field:String):Int
		return enforceRange(obj != null ? Reflect.field(obj, field) : null, field, 65535.0);

	static function requireEnforceUint32(obj:Dynamic, field:String):Int
		return enforceRange(obj != null ? Reflect.field(obj, field) : null, field, 4294967295.0);

	static function optionalEnforceUint32(obj:Dynamic, field:String, fallback:Int):Int {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (v == null) return fallback;
		return enforceRange(v, field, 4294967295.0);
	}

	static function requireInt(obj:Dynamic, field:String):Int
		return requireEnforceUint32(obj, field);

	static function optionalInt(obj:Dynamic, field:String, fallback:Int):Int {
		var v:Dynamic = obj != null ? Reflect.field(obj, field) : null;
		if (v == null) return fallback;
		return enforceRange(v, field, 4294967295.0);
	}
}
