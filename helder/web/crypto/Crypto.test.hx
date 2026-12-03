package helder.web.crypto;

import haxe.io.Bytes;
import helder.tools.test.Test;
import helder.web.crypto.CryptoBackend;
import helder.web.crypto.CryptoKey;

function expectCryptoError(fn:() -> Void, expectedName:String) {
	var caught:Null<CryptoError> = null;
	try {
		fn();
	} catch (e:CryptoError) {
		caught = e;
	}
	assert(caught != null, 'Expected CryptoError("$expectedName") but nothing was thrown');
	if (caught != null) equals(caught.name, expectedName);
}

function tests() {
	final subtle = Crypto.instance.subtle;
	final backend = CryptoBackends.current();

	describe("WebCrypto", () -> {
		test("getRandomValues and randomUUID", () -> {
			var buf = Bytes.alloc(32);
			var same = Crypto.instance.getRandomValues(buf);
			equals(same, buf);
			var nonZero = false;
			for (i in 0...buf.length) if (buf.get(i) != 0) nonZero = true;
			assert(nonZero);
			expectCryptoError(() -> Crypto.instance.getRandomValues(Bytes.alloc(65537)), "QuotaExceededError");

			var u1 = Crypto.instance.randomUUID();
			var u2 = Crypto.instance.randomUUID();
			equals(u1.length, 36);
			equals(u1.charAt(14), "4");
			assert(u1 != u2);
		});

		test("NotSupportedError on unknown algorithms and stub backends", () -> {
			expectCryptoError(() -> subtle.digest("MD5", Bytes.ofString("abc")), "NotSupportedError");
			expectCryptoError(() -> subtle.digest({name: "UNKNOWN-HASH"}, Bytes.ofString("abc")), "NotSupportedError");
			expectCryptoError(() -> subtle.generateKey({name: "CHACHA20"}, true, ["encrypt"]), "NotSupportedError");

			var stub = new SubtleCrypto(new BaseCryptoBackend());
			expectCryptoError(() -> stub.digest("SHA-256", Bytes.ofString("abc")), "NotSupportedError");
			expectCryptoError(() -> stub.generateKey({name: "AES-GCM", length: 128}, true, ["encrypt"]), "NotSupportedError");
		});

		if (!backend.available()) return;

		test("digest NIST vectors (SHA-1, SHA-256, SHA-384, SHA-512)", () -> {
			var empty = Bytes.alloc(0);
			var abc = Bytes.ofString("abc");

			equals(subtle.digest("SHA-1", empty).toHex(), "da39a3ee5e6b4b0d3255bfef95601890afd80709");
			equals(subtle.digest("sha-1", abc).toHex(), "a9993e364706816aba3e25717850c26c9cd0d89d");

			equals(subtle.digest("SHA-256", empty).toHex(), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
			equals(subtle.digest({name: "sha-256"}, abc).toHex(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");

			equals(subtle.digest("SHA-384", abc).toHex(),
				"cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7");

			equals(subtle.digest("SHA-512", abc).toHex(),
				"ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f");
		});

		test("HMAC RFC 4231 test vectors and JWK round-trip", () -> {
			var keyBytes = Bytes.ofString("Jefe");
			var msg = Bytes.ofString("what do ya want for nothing?");

			var k256 = subtle.importKey("raw", keyBytes, {name: "HMAC", hash: "SHA-256"}, true, ["sign", "verify"]);
			var sig256 = subtle.sign("HMAC", k256, msg);
			equals(sig256.toHex(), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
			assert(subtle.verify("HMAC", k256, sig256, msg));
			var badSig = sig256.sub(0, sig256.length);
			badSig.set(0, badSig.get(0) ^ 1);
			assert(!subtle.verify("HMAC", k256, badSig, msg));
			assert(!subtle.verify("HMAC", k256, sig256, Bytes.ofString("tampered")));

			var k384 = subtle.importKey("raw", keyBytes, {name: "HMAC", hash: "SHA-384"}, true, ["sign", "verify"]);
			equals(subtle.sign("HMAC", k384, msg).toHex(),
				"af45d2e376484031617f78d2b58a6b1b9c7ef464f5a01b47e42ec3736322445e8e2240ca5e69e2c78b3239ecfab21649");

			var k512 = subtle.importKey("raw", keyBytes, {name: "HMAC", hash: "SHA-512"}, true, ["sign", "verify"]);
			equals(subtle.sign("HMAC", k512, msg).toHex(),
				"164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737");

			var jwk = subtle.exportKey("jwk", k256);
			equals(Reflect.field(jwk, "kty"), "oct");
			equals(Reflect.field(jwk, "alg"), "HS256");
			var reimported = subtle.importKey("jwk", jwk, {name: "HMAC", hash: "SHA-256"}, false, ["verify"]);
			assert(subtle.verify("HMAC", reimported, sig256, msg));
			expectCryptoError(() -> subtle.exportKey("raw", reimported), "InvalidAccessError");
			expectCryptoError(() -> subtle.sign("HMAC", reimported, msg), "InvalidAccessError");
		});

		test("AES-GCM NIST SP 800-38D vectors, AAD, non-12B IV, and tamper rejection", () -> {
			var zeroKey = subtle.importKey("raw", Bytes.alloc(16), "AES-GCM", true, ["encrypt", "decrypt"]);
			var zeroIv = Bytes.alloc(12);

			// Test Case 1: empty plaintext
			var tc1 = subtle.encrypt({name: "AES-GCM", iv: zeroIv}, zeroKey, Bytes.alloc(0));
			equals(tc1.toHex(), "58e2fccefa7e3061367f1d57a4e7455a");
			equals(subtle.decrypt({name: "AES-GCM", iv: zeroIv}, zeroKey, tc1).length, 0);

			// Test Case 2: 16 zero bytes
			var tc2 = subtle.encrypt({name: "AES-GCM", iv: zeroIv}, zeroKey, Bytes.alloc(16));
			equals(tc2.toHex(), "0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf");
			equals(subtle.decrypt({name: "AES-GCM", iv: zeroIv}, zeroKey, tc2).toHex(), Bytes.alloc(16).toHex());

			// Test Case 4: non-zero key, IV, plaintext, and AAD
			var k4 = subtle.importKey("raw", Bytes.ofHex("feffe9928665731c6d6a8f9467308308"), "AES-GCM", true, ["encrypt", "decrypt"]);
			var iv4 = Bytes.ofHex("cafebabefacedbaddecaf888");
			var pt4 = Bytes.ofHex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39");
			var aad4 = Bytes.ofHex("feedfacedeadbeeffeedfacedeadbeefabaddad2");
			var ct4 = subtle.encrypt({name: "AES-GCM", iv: iv4, additionalData: aad4}, k4, pt4);
			equals(ct4.toHex(),
				"42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e0915bc94fbc3221a5db94fae95ae7121a47");
			equals(subtle.decrypt({name: "AES-GCM", iv: iv4, additionalData: aad4}, k4, ct4).toHex(), pt4.toHex());

			// Tampered tag or wrong AAD fails with OperationError
			var badCt = ct4.sub(0, ct4.length);
			badCt.set(badCt.length - 1, badCt.get(badCt.length - 1) ^ 0xff);
			expectCryptoError(() -> subtle.decrypt({name: "AES-GCM", iv: iv4, additionalData: aad4}, k4, badCt), "OperationError");
			expectCryptoError(() -> subtle.decrypt({name: "AES-GCM", iv: iv4, additionalData: Bytes.ofString("wrong")}, k4, ct4), "OperationError");

			// Non-12B IV + 96-bit tag round-trip with generated 256-bit key
			var k256:CryptoKey = subtle.generateKey({name: "AES-GCM", length: 256}, true, ["encrypt", "decrypt"]);
			var iv16 = Bytes.ofHex("00112233445566778899aabbccddeeff");
			var msg = Bytes.ofString("Hello WebCrypto AES-256-GCM!");
			var enc = subtle.encrypt({name: "AES-GCM", iv: iv16, tagLength: 96}, k256, msg);
			equals(enc.length, msg.length + 12);
			equals(subtle.decrypt({name: "AES-GCM", iv: iv16, tagLength: 96}, k256, enc).toString(), "Hello WebCrypto AES-256-GCM!");
		});

		test("AES-CBC NIST SP 800-38A vector and padding round-trip", () -> {
			var key = subtle.importKey("raw", Bytes.ofHex("2b7e151628aed2a6abf7158809cf4f3c"), "AES-CBC", true, ["encrypt", "decrypt"]);
			var iv = Bytes.ofHex("000102030405060708090a0b0c0d0e0f");
			var pt = Bytes.ofHex("6bc1bee22e409f96e93d7e117393172a");
			var ct = subtle.encrypt({name: "AES-CBC", iv: iv}, key, pt);
			equals(ct.length, 32); // 16B data + 16B PKCS#7 padding block
			equals(ct.sub(0, 16).toHex(), "7649abac8119b246cee98e9b12e9197d");
			equals(subtle.decrypt({name: "AES-CBC", iv: iv}, key, ct).toHex(), pt.toHex());

			for (s in ["", "a", "0123456789abcdef", "The quick brown fox jumps over the lazy dog"]) {
				var c = subtle.encrypt({name: "AES-CBC", iv: iv}, key, Bytes.ofString(s));
				equals(subtle.decrypt({name: "AES-CBC", iv: iv}, key, c).toString(), s);
			}
		});

		test("AES-CTR NIST SP 800-38A vector and partial block", () -> {
			var key = subtle.importKey("raw", Bytes.ofHex("2b7e151628aed2a6abf7158809cf4f3c"), "AES-CTR", true, ["encrypt", "decrypt"]);
			var ctr = Bytes.ofHex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff");
			var pt = Bytes.ofHex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51");
			var ct = subtle.encrypt({name: "AES-CTR", counter: ctr, length: 64}, key, pt);
			equals(ct.toHex(), "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff");
			equals(subtle.decrypt({name: "AES-CTR", counter: ctr, length: 64}, key, ct).toHex(), pt.toHex());

			var shortMsg = Bytes.ofString("hello ctr mode!");
			var shortCt = subtle.encrypt({name: "AES-CTR", counter: ctr, length: 32}, key, shortMsg);
			equals(shortCt.length, shortMsg.length);
			equals(subtle.decrypt({name: "AES-CTR", counter: ctr, length: 32}, key, shortCt).toString(), "hello ctr mode!");
		});

		test("AES-KW RFC 3394 vector and wrapKey/unwrapKey", () -> {
			var kek = subtle.importKey("raw", Bytes.ofHex("000102030405060708090a0b0c0d0e0f"), "AES-KW", true, ["wrapKey", "unwrapKey"]);
			var inner = subtle.importKey("raw", Bytes.ofHex("00112233445566778899aabbccddeeff"), "AES-GCM", true, ["encrypt", "decrypt"]);
			var wrapped = subtle.wrapKey("raw", inner, kek, "AES-KW");
			equals(wrapped.toHex(), "1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5");
			var unwrapped = subtle.unwrapKey("raw", wrapped, kek, "AES-KW", "AES-GCM", true, ["encrypt", "decrypt"]);
			equals((subtle.exportKey("raw", unwrapped) : Bytes).toHex(), "00112233445566778899aabbccddeeff");

			// JWK wrap/unwrap via AES-GCM
			var wrapGcm:CryptoKey = subtle.generateKey({name: "AES-GCM", length: 128}, true, ["wrapKey", "unwrapKey"]);
			var iv = Bytes.ofHex("0102030405060708090a0b0c");
			var wJwk = subtle.wrapKey("jwk", inner, wrapGcm, {name: "AES-GCM", iv: iv});
			var uJwk = subtle.unwrapKey("jwk", wJwk, wrapGcm, {name: "AES-GCM", iv: iv}, "AES-GCM", true, ["encrypt"]);
			equals((subtle.exportKey("raw", uJwk) : Bytes).toHex(), "00112233445566778899aabbccddeeff");
		});

		test("PBKDF2 RFC 6070 vectors and deriveKey", () -> {
			var base = subtle.importKey("raw", Bytes.ofString("password"), "PBKDF2", false, ["deriveBits", "deriveKey"]);
			expectCryptoError(() -> subtle.importKey("raw", Bytes.ofString("password"), "PBKDF2", true, ["deriveBits"]), "SyntaxError");

			var salt = Bytes.ofString("salt");
			equals(subtle.deriveBits({name: "PBKDF2", salt: salt, iterations: 1, hash: "SHA-1"}, base, 160).toHex(),
				"0c60c80f961f0e71f3a9b524af6012062fe037a6");
			equals(subtle.deriveBits({name: "PBKDF2", salt: salt, iterations: 2, hash: "SHA-1"}, base, 160).toHex(),
				"ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957");
			equals(subtle.deriveBits({name: "PBKDF2", salt: salt, iterations: 1, hash: "SHA-256"}, base, 256).toHex(),
				"120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b");

			var derivedAes = subtle.deriveKey({name: "PBKDF2", salt: salt, iterations: 1, hash: "SHA-256"}, base, {name: "AES-GCM", length: 256}, true,
				["encrypt", "decrypt"]);
			equals((subtle.exportKey("raw", derivedAes) : Bytes).toHex(),
				"120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b");
		});

		test("HKDF RFC 5869 test vectors", () -> {
			// Test Case 1
			var ikm = Bytes.ofHex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b");
			var salt = Bytes.ofHex("000102030405060708090a0b0c");
			var info = Bytes.ofHex("f0f1f2f3f4f5f6f7f8f9");
			var base = subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits", "deriveKey"]);
			equals(subtle.deriveBits({name: "HKDF", hash: "SHA-256", salt: salt, info: info}, base, 42 * 8).toHex(),
				"3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865");

			// Test Case 3 (zero-length salt and info)
			equals(subtle.deriveBits({name: "HKDF", hash: "SHA-256", salt: Bytes.alloc(0), info: Bytes.alloc(0)}, base, 42 * 8).toHex(),
				"8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8");
		});

		#if (target.name == "hxmc")
		if (hxmc.Platform.os() == hxmc.Platform.MACOS) {
			test("RSA RSASSA-PKCS1-v1_5, RSA-PSS, RSA-OAEP and SPKI/PKCS8/JWK round-trip", () -> {
				var pubExp = Bytes.ofHex("010001");
				var msg = Bytes.ofString("Sign and encrypt this RSA message");

				// RSASSA-PKCS1-v1_5
				var rsaPair:CryptoKeyPair = subtle.generateKey({name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: pubExp, hash: "SHA-256"}, true,
					["sign", "verify"]);
				equals(rsaPair.publicKey.type, "public");
				equals(rsaPair.privateKey.type, "private");
				var sig = subtle.sign("RSASSA-PKCS1-v1_5", rsaPair.privateKey, msg);
				equals(sig.length, 256);
				assert(subtle.verify("RSASSA-PKCS1-v1_5", rsaPair.publicKey, sig, msg));
				assert(!subtle.verify("RSASSA-PKCS1-v1_5", rsaPair.publicKey, sig, Bytes.ofString("wrong")));

				// SPKI / PKCS8 / JWK export & import round-trip
				var spki:Bytes = subtle.exportKey("spki", rsaPair.publicKey);
				var pkcs8:Bytes = subtle.exportKey("pkcs8", rsaPair.privateKey);
				var pubJwk = subtle.exportKey("jwk", rsaPair.publicKey);
				var privJwk = subtle.exportKey("jwk", rsaPair.privateKey);

				var pubFromSpki = subtle.importKey("spki", spki, {name: "RSASSA-PKCS1-v1_5", hash: "SHA-256"}, true, ["verify"]);
				var privFromPkcs8 = subtle.importKey("pkcs8", pkcs8, {name: "RSASSA-PKCS1-v1_5", hash: "SHA-256"}, true, ["sign"]);
				var pubFromJwk = subtle.importKey("jwk", pubJwk, {name: "RSASSA-PKCS1-v1_5", hash: "SHA-256"}, true, ["verify"]);
				var privFromJwk = subtle.importKey("jwk", privJwk, {name: "RSASSA-PKCS1-v1_5", hash: "SHA-256"}, true, ["sign"]);

				assert(subtle.verify("RSASSA-PKCS1-v1_5", pubFromSpki, sig, msg));
				assert(subtle.verify("RSASSA-PKCS1-v1_5", pubFromJwk, subtle.sign("RSASSA-PKCS1-v1_5", privFromPkcs8, msg), msg));
				assert(subtle.verify("RSASSA-PKCS1-v1_5", pubFromSpki, subtle.sign("RSASSA-PKCS1-v1_5", privFromJwk, msg), msg));

				// RSA-PSS (hash-length salt + custom salt lengths)
				var pssPub = subtle.importKey("spki", spki, {name: "RSA-PSS", hash: "SHA-256"}, true, ["verify"]);
				var pssPriv = subtle.importKey("pkcs8", pkcs8, {name: "RSA-PSS", hash: "SHA-256"}, true, ["sign"]);
				for (saltLen in [32, 16, 0]) {
					var pssSig = subtle.sign({name: "RSA-PSS", saltLength: saltLen}, pssPriv, msg);
					assert(subtle.verify({name: "RSA-PSS", saltLength: saltLen}, pssPub, pssSig, msg));
					assert(!subtle.verify({name: "RSA-PSS", saltLength: saltLen}, pssPub, pssSig, Bytes.ofString("wrong")));
				}

				// RSA-OAEP (default empty label + custom label)
				var oaepPub = subtle.importKey("spki", spki, {name: "RSA-OAEP", hash: "SHA-256"}, true, ["encrypt"]);
				var oaepPriv = subtle.importKey("pkcs8", pkcs8, {name: "RSA-OAEP", hash: "SHA-256"}, true, ["decrypt"]);
				var ct = subtle.encrypt("RSA-OAEP", oaepPub, msg);
				equals(subtle.decrypt("RSA-OAEP", oaepPriv, ct).toString(), msg.toString());

				var label = Bytes.ofString("custom-oaep-label");
				var ctLabel = subtle.encrypt({name: "RSA-OAEP", label: label}, oaepPub, msg);
				equals(subtle.decrypt({name: "RSA-OAEP", label: label}, oaepPriv, ctLabel).toString(), msg.toString());
				expectCryptoError(() -> subtle.decrypt({name: "RSA-OAEP", label: Bytes.ofString("wrong")}, oaepPriv, ctLabel), "OperationError");
			});

			test("ECDSA (P-256, P-384) and ECDH key exchange with raw/SPKI/PKCS8/JWK", () -> {
				var msg = Bytes.ofString("ECDSA test message");

				// ECDSA P-256
				var ec256:CryptoKeyPair = subtle.generateKey({name: "ECDSA", namedCurve: "P-256"}, true, ["sign", "verify"]);
				var sig256 = subtle.sign({name: "ECDSA", hash: "SHA-256"}, ec256.privateKey, msg);
				equals(sig256.length, 64);
				assert(subtle.verify({name: "ECDSA", hash: "SHA-256"}, ec256.publicKey, sig256, msg));
				assert(!subtle.verify({name: "ECDSA", hash: "SHA-256"}, ec256.publicKey, sig256, Bytes.ofString("tampered")));

				// Export & import raw, spki, pkcs8, jwk
				var rawPub:Bytes = subtle.exportKey("raw", ec256.publicKey);
				equals(rawPub.length, 65);
				var spkiPub:Bytes = subtle.exportKey("spki", ec256.publicKey);
				var pkcs8Priv:Bytes = subtle.exportKey("pkcs8", ec256.privateKey);
				var jwkPub = subtle.exportKey("jwk", ec256.publicKey);
				var jwkPriv = subtle.exportKey("jwk", ec256.privateKey);

				var pubRaw = subtle.importKey("raw", rawPub, {name: "ECDSA", namedCurve: "P-256"}, true, ["verify"]);
				var pubSpki = subtle.importKey("spki", spkiPub, {name: "ECDSA", namedCurve: "P-256"}, true, ["verify"]);
				var privPkcs8 = subtle.importKey("pkcs8", pkcs8Priv, {name: "ECDSA", namedCurve: "P-256"}, true, ["sign"]);
				var pubJwk = subtle.importKey("jwk", jwkPub, {name: "ECDSA", namedCurve: "P-256"}, true, ["verify"]);
				var privJwk = subtle.importKey("jwk", jwkPriv, {name: "ECDSA", namedCurve: "P-256"}, true, ["sign"]);

				assert(subtle.verify({name: "ECDSA", hash: "SHA-256"}, pubRaw, sig256, msg));
				assert(subtle.verify({name: "ECDSA", hash: "SHA-256"}, pubSpki, subtle.sign({name: "ECDSA", hash: "SHA-256"}, privPkcs8, msg), msg));
				assert(subtle.verify({name: "ECDSA", hash: "SHA-256"}, pubJwk, subtle.sign({name: "ECDSA", hash: "SHA-256"}, privJwk, msg), msg));

				// ECDSA P-384
				var ec384:CryptoKeyPair = subtle.generateKey({name: "ECDSA", namedCurve: "P-384"}, true, ["sign", "verify"]);
				var sig384 = subtle.sign({name: "ECDSA", hash: "SHA-384"}, ec384.privateKey, msg);
				equals(sig384.length, 96);
				assert(subtle.verify({name: "ECDSA", hash: "SHA-384"}, ec384.publicKey, sig384, msg));

				// ECDH P-256 & P-384
				for (curve in ["P-256", "P-384"]) {
					var a:CryptoKeyPair = subtle.generateKey({name: "ECDH", namedCurve: curve}, true, ["deriveBits", "deriveKey"]);
					var b:CryptoKeyPair = subtle.generateKey({name: "ECDH", namedCurve: curve}, true, ["deriveBits", "deriveKey"]);
					var sA = subtle.deriveBits({name: "ECDH", "public": b.publicKey}, a.privateKey, 256);
					var sB = subtle.deriveBits({name: "ECDH", "public": a.publicKey}, b.privateKey, 256);
					equals(sA.length, 32);
					equals(sA.toHex(), sB.toHex());

					var kA = subtle.deriveKey({name: "ECDH", "public": b.publicKey}, a.privateKey, {name: "AES-GCM", length: 256}, true, ["encrypt"]);
					var kB = subtle.deriveKey({name: "ECDH", "public": a.publicKey}, b.privateKey, {name: "AES-GCM", length: 256}, true, ["decrypt"]);
					var iv = Bytes.ofHex("000102030405060708090a0b");
					var ct = subtle.encrypt({name: "AES-GCM", iv: iv}, kA, Bytes.ofString("ecdh secret"));
					equals(subtle.decrypt({name: "AES-GCM", iv: iv}, kB, ct).toString(), "ecdh secret");
				}

				// Ed25519 pure-Haxe sign/verify
				var ed:CryptoKeyPair = subtle.generateKey("Ed25519", true, ["sign", "verify"]);
				var edMsg = Bytes.ofString("hello ed25519");
				var edSig = subtle.sign("Ed25519", ed.privateKey, edMsg);
				equals(edSig.length, 64);
				equals(subtle.verify("Ed25519", ed.publicKey, edSig, edMsg), true);
				expectCryptoError(() -> subtle.generateKey("UnknownAlgorithm", true, ["sign"]), "NotSupportedError");
			});
		}
		#end
	});
}
