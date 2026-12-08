package helder.platform.windows;

import haxe.io.Bytes;
import helder.web.crypto.CryptoBackend;
import helder.web.crypto.CryptoError;
import helder.web.crypto.KeyFormat;
import hxmc.unsafe.*;

// Windows WebCrypto backend over CNG (bcrypt.dll). Covers SHA-1/256/384/512,
// HMAC, AES-CBC/CTR/GCM/KW, PBKDF2, and HKDF; asymmetric operations not yet
// wired throw NotSupportedError.
@:hxmc.unsafe(gc)
class Crypto extends BaseCryptoBackend {
	public function new() {
		super();
	}

	override public function available():Bool
		return true;

	static function cngHashName(hash:String):String
		return switch hash {
			case "SHA-1": "SHA1";
			case "SHA-256": "SHA256";
			case "SHA-384": "SHA384";
			case "SHA-512": "SHA512";
			case _: throw CryptoError.notSupported('Unsupported digest algorithm: $hash');
		}

	static function openAlg(algName:String, flags:Int):Ptr
		return Arena.scopedValue(a -> {
			var h = a.alloc(8, 8);
			Mem.setPtr(h, 0, Ptr.nil());
			var st = Cng.BCryptOpenAlgorithmProvider(h, a.wstring(algName), Ptr.nil(), flags);
			if (st != 0) throw CryptoError.operationError('BCryptOpenAlgorithmProvider($algName) failed: $st');
			Mem.getPtr(h, 0);
		});

	static function copyBytes(a:Arena, b:Bytes):Ptr {
		var p = a.alloc(b.length > 0 ? b.length : 1, 1);
		if (b.length > 0) LibC.memcpy(p, BytesPtr.of(b, 0, b.length), (b.length : hxmc.I64));
		return p;
	}

	override public function digest(hash:String, data:Bytes):Bytes {
		var alg = openAlg(cngHashName(hash), 0);
		var len = KeyFormat.hashLength(hash);
		var out = Bytes.alloc(len);
		try Arena.scoped(a -> {
			var inP = copyBytes(a, data);
			var outP = a.alloc(len, 1);
			var st = Cng.BCryptHash(alg, Ptr.nil(), 0, inP, data.length, outP, len);
			if (st != 0) throw CryptoError.operationError('BCryptHash failed: $st');
			BytesPtr.copyIn(out, 0, outP, len);
		}) catch (e:Dynamic) {
			Cng.BCryptCloseAlgorithmProvider(alg, 0);
			throw e;
		}
		Cng.BCryptCloseAlgorithmProvider(alg, 0);
		return out;
	}

	override public function hmacSign(hash:String, key:Bytes, data:Bytes):Bytes {
		var alg = openAlg(cngHashName(hash), 8); // BCRYPT_ALG_HANDLE_HMAC_FLAG = 0x8
		var len = KeyFormat.hashLength(hash);
		var out = Bytes.alloc(len);
		try Arena.scoped(a -> {
			var kP = copyBytes(a, key);
			var dP = copyBytes(a, data);
			var outP = a.alloc(len, 1);
			var st = Cng.BCryptHash(alg, kP, key.length, dP, data.length, outP, len);
			if (st != 0) throw CryptoError.operationError('BCryptHash(HMAC) failed: $st');
			BytesPtr.copyIn(out, 0, outP, len);
		}) catch (e:Dynamic) {
			Cng.BCryptCloseAlgorithmProvider(alg, 0);
			throw e;
		}
		Cng.BCryptCloseAlgorithmProvider(alg, 0);
		return out;
	}

	function cngAes(encrypt:Bool, mode:String, pad:Bool, key:Bytes, iv:Null<Bytes>, data:Bytes):Bytes {
		if (key.length != 16 && key.length != 24 && key.length != 32)
			throw CryptoError.dataError('Invalid AES key length: ${key.length * 8} bits');
		var alg = openAlg("AES", 0);
		var keyHandle = Ptr.nil();
		var res = try Arena.scopedValue(a -> {
			var modeW = a.wstring(mode);
			var propW = a.wstring("ChainingMode");
			var st = Cng.BCryptSetProperty(alg, propW, modeW, (mode.length + 1) * 2, 0);
			if (st != 0) throw CryptoError.operationError('BCryptSetProperty(ChainingMode) failed: $st');
			var hKeySlot = a.alloc(8, 8);
			Mem.setPtr(hKeySlot, 0, Ptr.nil());
			var kP = copyBytes(a, key);
			st = Cng.BCryptGenerateSymmetricKey(alg, hKeySlot, Ptr.nil(), 0, kP, key.length, 0);
			if (st != 0) throw CryptoError.operationError('BCryptGenerateSymmetricKey failed: $st');
			keyHandle = Mem.getPtr(hKeySlot, 0);
			var ivCopy = Ptr.nil();
			var ivLen = 0;
			if (iv != null) {
				ivLen = iv.length;
				ivCopy = copyBytes(a, iv);
			}
			var inP = copyBytes(a, data);
			var outCap = data.length + 32;
			var outP = a.alloc(outCap, 16);
			var outLen:Ptr<Int32> = a.alloc(4, 4);
			outLen.value = 0;
			var flags = pad ? 1 : 0; // BCRYPT_BLOCK_PADDING = 1
			st = encrypt ? Cng.BCryptEncrypt(keyHandle, inP, data.length, Ptr.nil(), ivCopy, ivLen, outP, outCap, cast outLen,
				flags) : Cng.BCryptDecrypt(keyHandle, inP, data.length, Ptr.nil(), ivCopy, ivLen, outP, outCap, cast outLen, flags);
			if (st != 0) throw CryptoError.operationError('BCrypt AES failed: $st');
			var n = outLen.value;
			var out = Bytes.alloc(n);
			if (n > 0) BytesPtr.copyIn(out, 0, outP, n);
			out;
		}) catch (e:Dynamic) {
			if (!keyHandle.isNull()) Cng.BCryptDestroyKey(keyHandle);
			Cng.BCryptCloseAlgorithmProvider(alg, 0);
			throw e;
		};
		if (!keyHandle.isNull()) Cng.BCryptDestroyKey(keyHandle);
		Cng.BCryptCloseAlgorithmProvider(alg, 0);
		return res;
	}

	override function aesEcbEncrypt(key:Bytes, data:Bytes):Bytes {
		if (data.length % 16 != 0) throw CryptoError.operationError("AES-ECB input must be a multiple of 16 bytes");
		if (data.length == 0) return Bytes.alloc(0);
		return cngAes(true, "ChainingModeECB", false, key, null, data);
	}

	override function aesEcbDecrypt(key:Bytes, data:Bytes):Bytes {
		if (data.length % 16 != 0) throw CryptoError.operationError("AES-ECB input must be a multiple of 16 bytes");
		if (data.length == 0) return Bytes.alloc(0);
		return cngAes(false, "ChainingModeECB", false, key, null, data);
	}

	override public function aesCbcEncrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC IV must be 16 bytes");
		return cngAes(true, "ChainingModeCBC", true, key, iv, data);
	}

	override public function aesCbcDecrypt(key:Bytes, iv:Bytes, data:Bytes):Bytes {
		if (iv.length != 16) throw CryptoError.operationError("AES-CBC IV must be 16 bytes");
		if (data.length == 0 || data.length % 16 != 0) throw CryptoError.operationError("AES-CBC ciphertext must be a non-empty multiple of 16 bytes");
		return cngAes(false, "ChainingModeCBC", true, key, iv, data);
	}

	override public function pbkdf2(hash:String, password:Bytes, salt:Bytes, iterations:Int, lengthBytes:Int):Bytes {
		if (iterations < 1) throw CryptoError.operationError("PBKDF2 iterations must be positive");
		if (lengthBytes == 0) return Bytes.alloc(0);
		var alg = openAlg(cngHashName(hash), 8); // BCRYPT_ALG_HANDLE_HMAC_FLAG
		var out = Bytes.alloc(lengthBytes);
		try Arena.scoped(a -> {
			var pP = copyBytes(a, password);
			var sP = copyBytes(a, salt);
			var dP = a.alloc(lengthBytes, 1);
			var st = Cng.BCryptDeriveKeyPBKDF2(alg, pP, password.length, sP, salt.length, (iterations : hxmc.I64), dP, lengthBytes, 0);
			if (st != 0) throw CryptoError.operationError('BCryptDeriveKeyPBKDF2 failed: $st');
			BytesPtr.copyIn(out, 0, dP, lengthBytes);
		}) catch (e:Dynamic) {
			Cng.BCryptCloseAlgorithmProvider(alg, 0);
			throw e;
		}
		Cng.BCryptCloseAlgorithmProvider(alg, 0);
		return out;
	}
}

@:hxmc.c @:hxmc.lib("bcrypt")
private extern class Cng {
	static function BCryptOpenAlgorithmProvider(alg:Ptr, id:Ptr, impl:Ptr, flags:Int):Int;
	static function BCryptCloseAlgorithmProvider(alg:Ptr, flags:Int):Int;
	static function BCryptHash(alg:Ptr, secret:Ptr, secretLen:Int, input:Ptr, inputLen:Int, output:Ptr, outputLen:Int):Int;
	static function BCryptSetProperty(obj:Ptr, prop:Ptr, input:Ptr, inputLen:Int, flags:Int):Int;
	static function BCryptGenerateSymmetricKey(alg:Ptr, key:Ptr, obj:Ptr, objLen:Int, secret:Ptr, secretLen:Int, flags:Int):Int;
	static function BCryptDestroyKey(key:Ptr):Int;
	static function BCryptEncrypt(key:Ptr, input:Ptr, inputLen:Int, padInfo:Ptr, iv:Ptr, ivLen:Int, output:Ptr, outputLen:Int, result:Ptr, flags:Int):Int;
	static function BCryptDecrypt(key:Ptr, input:Ptr, inputLen:Int, padInfo:Ptr, iv:Ptr, ivLen:Int, output:Ptr, outputLen:Int, result:Ptr, flags:Int):Int;
	static function BCryptDeriveKeyPBKDF2(alg:Ptr, password:Ptr, passwordLen:Int, salt:Ptr, saltLen:Int, iterations:hxmc.I64, derived:Ptr,
		derivedLen:Int, flags:Int):Int;
}
