package helder.web.crypto;

import haxe.io.Bytes;

@:structInit
class RawKeyPair {
	public var publicKey:Bytes;
	public var privateKey:Bytes;
}

// Neutral interface for system cryptographic primitives (backed per platform in
// helder.platform.<target>.Crypto). Platform backends implement what the OS
// library provides and throw CryptoError.notSupported() where absent.
interface CryptoBackend {
	function available():Bool;
	function digest(hash:String, data:Bytes):Bytes;
	function hmacSign(hash:String, key:Bytes, data:Bytes):Bytes;
	function aesCbcEncrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes;
	function aesCbcDecrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes;
	function aesCbcDecryptStrict(key:Bytes, iv:Bytes, data:Bytes):Bytes;
	function aesCtr(key:Bytes, counter:Bytes, lengthBits:Int, data:Bytes):Bytes;
	function aesGcmEncrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes;
	function aesGcmDecrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes;
	function aesOcbEncrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes;
	function aesOcbDecrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes;
	function aesKwWrap(key:Bytes, data:Bytes):Bytes;
	function aesKwUnwrap(key:Bytes, data:Bytes):Bytes;
	function pbkdf2(hash:String, password:Bytes, salt:Bytes, iterations:Int, lengthBytes:Int):Bytes;
	function hkdf(hash:String, ikm:Bytes, salt:Bytes, info:Bytes, lengthBytes:Int):Bytes;
	function rsaGenerate(modulusBits:Int, publicExponent:Bytes):RawKeyPair;
	function rsaSignPkcs1(hash:String, privatePkcs1:Bytes, data:Bytes):Bytes;
	function rsaVerifyPkcs1(hash:String, publicPkcs1:Bytes, signature:Bytes, data:Bytes):Bool;
	function rsaSignPss(hash:String, privatePkcs1:Bytes, saltLength:Int, data:Bytes):Bytes;
	function rsaVerifyPss(hash:String, publicPkcs1:Bytes, saltLength:Int, signature:Bytes, data:Bytes):Bool;
	function rsaEncryptOaep(hash:String, publicPkcs1:Bytes, label:Null<Bytes>, data:Bytes):Bytes;
	function rsaDecryptOaep(hash:String, privatePkcs1:Bytes, label:Null<Bytes>, data:Bytes):Bytes;
	function ecGenerate(curve:String):RawKeyPair;
	function ecSign(curve:String, hash:String, privateX963:Bytes, data:Bytes):Bytes;
	function ecVerify(curve:String, hash:String, publicX963:Bytes, signature:Bytes, data:Bytes):Bool;
	function ecdhDerive(curve:String, privateX963:Bytes, publicX963:Bytes):Bytes;
	function ed25519Generate():RawKeyPair;
	function ed25519Sign(privateRaw:Bytes, data:Bytes):Bytes;
	function ed25519Verify(publicRaw:Bytes, signature:Bytes, data:Bytes):Bool;
}

// Default base backend: returns available() == false and throws NotSupportedError
// for any operation a platform backend does not override. Subclasses that provide
// aesEcbEncrypt/aesEcbDecrypt and hmacSign automatically get AES-CTR, AES-GCM,
// AES-KW, and HKDF composed over those system primitives.
class BaseCryptoBackend implements CryptoBackend {
	public function new() {}

	public function available():Bool
		return false;

	function aesEcbEncrypt(key:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported("AES-ECB is not supported on this platform");

	function aesEcbDecrypt(key:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported("AES-ECB is not supported on this platform");

	public function digest(hash:String, data:Bytes):Bytes
		throw CryptoError.notSupported('Digest "$hash" is not supported on this platform');

	public function hmacSign(hash:String, key:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported('HMAC "$hash" is not supported on this platform');

	public function aesCbcEncrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported("AES-CBC is not supported on this platform");

	public function aesCbcDecrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported("AES-CBC is not supported on this platform");

	public function aesCbcDecryptStrict(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-CBC is not supported on this platform");
		return try KeyFormat.aesCbcDecrypt(aesEcbDecrypt, key, iv, data) catch (e:CryptoError) {
			if (e.name == "NotSupportedError") aesCbcDecrypt(key, iv, data) else throw e;
		};
	}

	public function aesCtr(key:Bytes, counter:Bytes, lengthBits:Int, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-CTR is not supported on this platform");
		return KeyFormat.aesCtr(aesEcbEncrypt, key, counter, lengthBits, data);
	}

	public function aesGcmEncrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-GCM is not supported on this platform");
		return KeyFormat.aesGcmEncrypt(aesEcbEncrypt, key, iv, aad, tagBits, data);
	}

	public function aesGcmDecrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-GCM is not supported on this platform");
		return KeyFormat.aesGcmDecrypt(aesEcbEncrypt, key, iv, aad, tagBits, data);
	}

	public function aesOcbEncrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-OCB is not supported on this platform");
		return KeyFormat.aesOcbEncrypt(aesEcbEncrypt, key, iv, aad, tagBits, data);
	}

	public function aesOcbDecrypt(key:Bytes, iv:Bytes, aad:Null<Bytes>, tagBits:Int, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-OCB is not supported on this platform");
		return KeyFormat.aesOcbDecrypt(aesEcbEncrypt, aesEcbDecrypt, key, iv, aad, tagBits, data);
	}

	public function aesKwWrap(key:Bytes, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-KW is not supported on this platform");
		return KeyFormat.aesKwWrap(aesEcbEncrypt, key, data);
	}

	public function aesKwUnwrap(key:Bytes, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("AES-KW is not supported on this platform");
		return KeyFormat.aesKwUnwrap(aesEcbDecrypt, key, data);
	}

	public function pbkdf2(hash:String, password:Bytes, salt:Bytes, iterations:Int, lengthBytes:Int):Bytes
		throw CryptoError.notSupported('PBKDF2 "$hash" is not supported on this platform');

	public function hkdf(hash:String, ikm:Bytes, salt:Bytes, info:Bytes, lengthBytes:Int):Bytes {
		if (!available()) throw CryptoError.notSupported('HKDF "$hash" is not supported on this platform');
		return KeyFormat.hkdf(hmacSign, hash, ikm, salt, info, lengthBytes);
	}

	public function rsaGenerate(modulusBits:Int, publicExponent:Bytes):RawKeyPair
		throw CryptoError.notSupported("RSA key generation is not supported on this platform");

	public function rsaSignPkcs1(hash:String, privatePkcs1:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported("RSASSA-PKCS1-v1_5 is not supported on this platform");

	public function rsaVerifyPkcs1(hash:String, publicPkcs1:Bytes, signature:Bytes, data:Bytes):Bool
		throw CryptoError.notSupported("RSASSA-PKCS1-v1_5 is not supported on this platform");

	public function rsaSignPss(hash:String, privatePkcs1:Bytes, saltLength:Int, data:Bytes):Bytes
		throw CryptoError.notSupported("RSA-PSS is not supported on this platform");

	public function rsaVerifyPss(hash:String, publicPkcs1:Bytes, saltLength:Int, signature:Bytes, data:Bytes):Bool
		throw CryptoError.notSupported("RSA-PSS is not supported on this platform");

	public function rsaEncryptOaep(hash:String, publicPkcs1:Bytes, label:Null<Bytes>, data:Bytes):Bytes
		throw CryptoError.notSupported("RSA-OAEP is not supported on this platform");

	public function rsaDecryptOaep(hash:String, privatePkcs1:Bytes, label:Null<Bytes>, data:Bytes):Bytes
		throw CryptoError.notSupported("RSA-OAEP is not supported on this platform");

	public function ecGenerate(curve:String):RawKeyPair
		throw CryptoError.notSupported('EC "$curve" key generation is not supported on this platform');

	public function ecSign(curve:String, hash:String, privateX963:Bytes, data:Bytes):Bytes
		throw CryptoError.notSupported('ECDSA "$curve" is not supported on this platform');

	public function ecVerify(curve:String, hash:String, publicX963:Bytes, signature:Bytes, data:Bytes):Bool
		throw CryptoError.notSupported('ECDSA "$curve" is not supported on this platform');

	public function ecdhDerive(curve:String, privateX963:Bytes, publicX963:Bytes):Bytes
		throw CryptoError.notSupported('ECDH "$curve" is not supported on this platform');

	public function ed25519Generate():RawKeyPair {
		if (!available()) throw CryptoError.notSupported("Ed25519 is not supported on this platform");
		return Curve25519.ed25519Generate(d -> digest("SHA-512", d));
	}

	public function ed25519Sign(privateRaw:Bytes, data:Bytes):Bytes {
		if (!available()) throw CryptoError.notSupported("Ed25519 is not supported on this platform");
		return Curve25519.ed25519Sign(d -> digest("SHA-512", d), privateRaw, data);
	}

	public function ed25519Verify(publicRaw:Bytes, signature:Bytes, data:Bytes):Bool {
		if (!available()) throw CryptoError.notSupported("Ed25519 is not supported on this platform");
		return Curve25519.ed25519Verify(d -> digest("SHA-512", d), publicRaw, signature, data);
	}
}

class CryptoBackends {
	static var cached:Null<CryptoBackend> = null;

	public static function current():CryptoBackend {
		if (cached != null) return cached;
		#if (target.name != "hxmc")
		return cached = new helder.platform.headless.Crypto();
		#elseif (hxmc.target == "wasm32-wasi")
		return cached = new helder.platform.web.Crypto();
		#else
		#if (!helder.os || helder.os == "macos" || helder.os == "ios")
		if (hxmc.Platform.os() == hxmc.Platform.MACOS) return cached = new helder.platform.apple.Crypto();
		#end
		#if (!helder.os || helder.os == "android")
		if (hxmc.Platform.target() >= 9) return cached = new helder.platform.android.Crypto();
		#end
		#if (!helder.os || helder.os == "windows")
		if (hxmc.Platform.os() == hxmc.Platform.WINDOWS) return cached = new helder.platform.windows.Crypto();
		#end
		#if (!helder.os || helder.os == "linux")
		if (hxmc.Platform.os() == hxmc.Platform.LINUX) return cached = new helder.platform.linux.Crypto();
		#end
		return cached = new helder.platform.headless.Crypto();
		#end
	}
}
