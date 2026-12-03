package helder.web.crypto;

import haxe.io.Bytes;

// W3C Web Cryptography API's Crypto interface: getRandomValues, randomUUID,
// and lazy subtle (SubtleCrypto).
@:typescript
class Crypto {
	public static final instance:Crypto = new Crypto();

	// (its script object, once made: WebBind)
	@:noCompletion public var script:Dynamic = null;

	public var subtle(get, never):SubtleCrypto;

	@:noCompletion var _subtle:Null<SubtleCrypto> = null;

	@:noCompletion public function new() {}

	function get_subtle():SubtleCrypto {
		var s = _subtle;
		if (s == null) _subtle = s = SubtleCrypto.instance;
		return s;
	}

	public function getRandomValues(buffer:Bytes):Bytes {
		if (buffer.length > 65536) throw CryptoError.quotaExceeded("getRandomValues cannot fill more than 65536 bytes");
		if (buffer.length > 0) {
			var r = Entropy.bytes(buffer.length);
			buffer.blit(0, r, 0, buffer.length);
		}
		return buffer;
	}

	public function randomUUID():String {
		var b = Entropy.bytes(16);
		b.set(6, (b.get(6) & 0x0f) | 0x40);
		b.set(8, (b.get(8) & 0x3f) | 0x80);
		var h = b.toHex();
		return h.substr(0, 8) + "-" + h.substr(8, 4) + "-" + h.substr(12, 4) + "-" + h.substr(16, 4) + "-" + h.substr(20);
	}
}
