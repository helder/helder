package helder.platform.linux;

import haxe.io.Bytes;
import helder.web.crypto.CryptoBackend;
import helder.web.crypto.CryptoError;
import helder.web.crypto.KeyFormat;
import hxmc.unsafe.*;

// Linux WebCrypto backend over OpenSSL libcrypto (libcrypto.so.3 / libcrypto.so.1.1),
// loaded at runtime via helder.app.os.Dl. On static musl builds or systems without
// libcrypto, available() is false and operations throw NotSupportedError.
@:hxmc.unsafe(gc)
class Crypto extends BaseCryptoBackend {
	static var ready = 0;

	public function new() {
		super();
	}

	override public function available():Bool {
		if (ready == 0) {
			ready = (OpenSsl.load("libcrypto.so.3") == null || OpenSsl.load("libcrypto.so.1.1") == null) ? 1 : -1;
		}
		return ready > 0;
	}

	function requireLib():Void {
		if (!available()) throw CryptoError.notSupported("OpenSSL libcrypto is not available on this system");
	}

	static function evpMd(hash:String):Ptr
		return switch hash {
			case "SHA-1": OpenSsl.EVP_sha1();
			case "SHA-256": OpenSsl.EVP_sha256();
			case "SHA-384": OpenSsl.EVP_sha384();
			case "SHA-512": OpenSsl.EVP_sha512();
			case _: throw CryptoError.notSupported('Unsupported digest algorithm: $hash');
		}

	static function evpAesCipher(cbc:Bool, keyLen:Int):Ptr
		return switch [cbc, keyLen] {
			case [false, 16]: OpenSsl.EVP_aes_128_ecb();
			case [false, 24]: OpenSsl.EVP_aes_192_ecb();
			case [false, 32]: OpenSsl.EVP_aes_256_ecb();
			case [true, 16]: OpenSsl.EVP_aes_128_cbc();
			case [true, 24]: OpenSsl.EVP_aes_192_cbc();
			case [true, 32]: OpenSsl.EVP_aes_256_cbc();
			case _: throw CryptoError.dataError('Invalid AES key length: ${keyLen * 8} bits');
		}

	static function copyBytes(a:Arena, b:Bytes):Ptr {
		var p = a.alloc(b.length > 0 ? b.length : 1, 1);
		if (b.length > 0) LibC.memcpy(p, BytesPtr.of(b, 0, b.length), (b.length : hxmc.I64));
		return p;
	}

	override public function digest(hash:String, data:Bytes):Bytes {
		requireLib();
		var md = evpMd(hash);
		var len = KeyFormat.hashLength(hash);
		var out = Bytes.alloc(len);
		Arena.scoped(a -> {
			var inP = copyBytes(a, data);
			var outP = a.alloc(len, 1);
			var outLen:Ptr<Int32> = a.alloc(4, 4);
			outLen.value = len;
			if (OpenSsl.EVP_Digest(inP, (data.length : hxmc.I64), outP, cast outLen, md, Ptr.nil()) != 1)
				throw CryptoError.operationError("EVP_Digest failed");
			BytesPtr.copyIn(out, 0, outP, len);
		});
		return out;
	}

	override public function hmacSign(hash:String, key:Bytes, data:Bytes):Bytes {
		requireLib();
		var md = evpMd(hash);
		var len = KeyFormat.hashLength(hash);
		var out = Bytes.alloc(len);
		Arena.scoped(a -> {
			var kP = copyBytes(a, key);
			var dP = copyBytes(a, data);
			var outP = a.alloc(len, 1);
			var outLen:Ptr<Int32> = a.alloc(4, 4);
			outLen.value = len;
			var r = OpenSsl.HMAC(md, kP, key.length, dP, (data.length : hxmc.I64), outP, cast outLen);
			if (r.isNull()) throw CryptoError.operationError("HMAC failed");
			BytesPtr.copyIn(out, 0, outP, len);
		});
		return out;
	}

	function evpCrypt(encrypt:Bool, cbc:Bool, padding:Bool, key:Bytes, iv:Null<Bytes>, data:Bytes):Bytes {
		requireLib();
		var cipher = evpAesCipher(cbc, key.length);
		var ctx = OpenSsl.EVP_CIPHER_CTX_new();
		if (ctx.isNull()) throw CryptoError.operationError("EVP_CIPHER_CTX_new failed");
		var res = try Arena.scopedValue(a -> {
			var kP = copyBytes(a, key);
			var ivP = iv != null ? copyBytes(a, iv) : Ptr.nil();
			var ok = OpenSsl.EVP_CipherInit_ex(ctx, cipher, Ptr.nil(), kP, ivP, encrypt ? 1 : 0);
			if (ok != 1) throw CryptoError.operationError("EVP_CipherInit_ex failed");
			OpenSsl.EVP_CIPHER_CTX_set_padding(ctx, padding ? 1 : 0);
			var outP = a.alloc(data.length + 32, 16);
			var len1:Ptr<Int32> = a.alloc(4, 4);
			var len2:Ptr<Int32> = a.alloc(4, 4);
			len1.value = 0;
			len2.value = 0;
			var inP = copyBytes(a, data);
			if (data.length > 0 && OpenSsl.EVP_CipherUpdate(ctx, outP, cast len1, inP, data.length) != 1)
				throw CryptoError.operationError("EVP_CipherUpdate failed");
			if (OpenSsl.EVP_CipherFinal_ex(ctx, outP.add(len1.value), cast len2) != 1)
				throw CryptoError.operationError("EVP_CipherFinal_ex failed");
			var total = len1.value + len2.value;
			var out = Bytes.alloc(total);
			if (total > 0) BytesPtr.copyIn(out, 0, outP, total);
			out;
		}) catch (e:Dynamic) {
			OpenSsl.EVP_CIPHER_CTX_free(ctx);
			throw e;
		};
		OpenSsl.EVP_CIPHER_CTX_free(ctx);
		return res;
	}

	override function aesEcbEncrypt(key:Bytes, data:Bytes):Bytes {
		if (data.length % 16 != 0) throw CryptoError.operationError("AES-ECB input must be a multiple of 16 bytes");
		if (data.length == 0) return Bytes.alloc(0);
		return evpCrypt(true, false, false, key, null, data);
	}

	override function aesEcbDecrypt(key:Bytes, data:Bytes):Bytes {
		if (data.length % 16 != 0) throw CryptoError.operationError("AES-ECB input must be a multiple of 16 bytes");
		if (data.length == 0) return Bytes.alloc(0);
		return evpCrypt(false, false, false, key, null, data);
	}

	override public function aesCbcEncrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC IV must be 16 bytes");
		return evpCrypt(true, true, true, key, iv, data);
	}

	override public function aesCbcDecrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC IV must be 16 bytes");
		if (data.length == 0 || data.length % 16 != 0) throw CryptoError.operationError("AES-CBC ciphertext must be a non-empty multiple of 16 bytes");
		return evpCrypt(false, true, true, key, iv, data);
	}

	override public function pbkdf2(hash:String, password:Bytes, salt:Bytes, iterations:Int, lengthBytes:Int):Bytes {
		requireLib();
		if (iterations < 1) throw CryptoError.operationError("PBKDF2 iterations must be positive");
		if (lengthBytes == 0) return Bytes.alloc(0);
		var md = evpMd(hash);
		var out = Bytes.alloc(lengthBytes);
		Arena.scoped(a -> {
			var pP = copyBytes(a, password);
			var sP = copyBytes(a, salt);
			var outP = a.alloc(lengthBytes, 1);
			if (OpenSsl.PKCS5_PBKDF2_HMAC(pP, password.length, sP, salt.length, iterations, md, lengthBytes, outP) != 1)
				throw CryptoError.operationError("PKCS5_PBKDF2_HMAC failed");
			BytesPtr.copyIn(out, 0, outP, lengthBytes);
		});
		return out;
	}
}

@:build(helder.app.os.Dl.build())
@:hxmc.unsafe(gc)
private class OpenSsl {
	static function EVP_sha1():Ptr;
	static function EVP_sha256():Ptr;
	static function EVP_sha384():Ptr;
	static function EVP_sha512():Ptr;
	static function EVP_Digest(data:Ptr, count:hxmc.I64, md:Ptr, size:Ptr, type:Ptr, impl:Ptr):Int;
	static function HMAC(evpMd:Ptr, key:Ptr, keyLen:Int, data:Ptr, dataLen:hxmc.I64, md:Ptr, mdLen:Ptr):Ptr;
	static function EVP_aes_128_ecb():Ptr;
	static function EVP_aes_192_ecb():Ptr;
	static function EVP_aes_256_ecb():Ptr;
	static function EVP_aes_128_cbc():Ptr;
	static function EVP_aes_192_cbc():Ptr;
	static function EVP_aes_256_cbc():Ptr;
	static function EVP_CIPHER_CTX_new():Ptr;
	static function EVP_CIPHER_CTX_free(ctx:Ptr):Void;
	static function EVP_CipherInit_ex(ctx:Ptr, cipher:Ptr, impl:Ptr, key:Ptr, iv:Ptr, enc:Int):Int;
	static function EVP_CIPHER_CTX_set_padding(ctx:Ptr, pad:Int):Int;
	static function EVP_CipherUpdate(ctx:Ptr, out:Ptr, outLen:Ptr, data:Ptr, inLen:Int):Int;
	static function EVP_CipherFinal_ex(ctx:Ptr, out:Ptr, outLen:Ptr):Int;
	static function PKCS5_PBKDF2_HMAC(pass:Ptr, passLen:Int, salt:Ptr, saltLen:Int, iter:Int, digest:Ptr, keyLen:Int, out:Ptr):Int;
}
