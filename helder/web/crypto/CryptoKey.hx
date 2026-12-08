package helder.web.crypto;

import haxe.io.Bytes;

// A public/private key pair returned by SubtleCrypto.generateKey for asymmetric algorithms.
@:typescript
typedef CryptoKeyPair = {
	publicKey:CryptoKey,
	privateKey:CryptoKey
};

// A cryptographic key (W3C Web Cryptography API's CryptoKey).
// Internal key material is kept in canonical bytes:
// - symmetric / PBKDF2 / HKDF: raw secret bytes
// - RSA public: PKCS#1 RSAPublicKey DER; RSA private: PKCS#1 RSAPrivateKey DER
// - EC public: ANSI X9.63 (04 || X || Y); EC private: ANSI X9.63 (04 || X || Y || d)
// - Ed25519: 32-byte raw public or private key
@:typescript
class CryptoKey {
	// (its script object, once made: WebBind)
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public var cachedAlgorithm:Dynamic = null;
	@:noCompletion public var cachedUsages:Dynamic = null;
	public final type:String;
	public final extractable:Bool;
	public var algorithm(get, never):Dynamic;
	public var usages(get, never):Array<String>;

	@:noCompletion @:allow(helder.web.crypto, helder.platform) final algoName:String;
	@:noCompletion @:allow(helder.web.crypto, helder.platform) final hashName:Null<String>;
	@:noCompletion @:allow(helder.web.crypto, helder.platform) final namedCurve:Null<String>;
	@:noCompletion @:allow(helder.web.crypto, helder.platform) final keyLength:Int;
	@:noCompletion @:allow(helder.web.crypto, helder.platform) final publicExponent:Null<Bytes>;
	@:noCompletion @:allow(helder.web.crypto, helder.platform) final raw:Null<Bytes>;
	@:noCompletion @:allow(helder.web.crypto, helder.platform) final handle:Int;
	@:noCompletion final ops:Array<String>;

	@:noCompletion @:allow(helder.web.crypto, helder.platform)
	function new(type:String, extractable:Bool, ops:Array<String>, algoName:String, raw:Null<Bytes>, ?hashName:String, ?namedCurve:String, keyLength = 0,
			?publicExponent:Bytes, handle = 0) {
		this.type = type;
		this.extractable = extractable;
		this.ops = ops;
		this.algoName = algoName;
		this.raw = raw;
		this.hashName = hashName;
		this.namedCurve = namedCurve;
		this.keyLength = keyLength;
		this.publicExponent = publicExponent;
		this.handle = handle;
	}

	function get_algorithm():Dynamic
		return switch algoName {
			case "HMAC":
				{name: "HMAC", hash: {name: hashName}, length: keyLength};
			case "AES-GCM" | "AES-CBC" | "AES-CTR" | "AES-KW" | "AES-OCB" | "KMAC128" | "KMAC256":
				{name: algoName, length: keyLength};
			case "RSASSA-PKCS1-v1_5" | "RSA-PSS" | "RSA-OAEP":
				var pe = publicExponent != null ? publicExponent.sub(0, publicExponent.length) : Bytes.ofHex("010001");
				{name: algoName, modulusLength: keyLength, publicExponent: pe, hash: {name: hashName}};
			case "ECDSA" | "ECDH":
				{name: algoName, namedCurve: namedCurve};
			case _:
				{name: algoName};
		}

	function get_usages():Array<String>
		return ops.copy();

	@:noCompletion public function hasUsage(u:String):Bool
		return ops.indexOf(u) >= 0;
}
