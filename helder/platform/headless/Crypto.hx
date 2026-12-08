package helder.platform.headless;

import helder.web.crypto.CryptoBackend;

// Headless WebCrypto backend stub (no OS crypto library; throws NotSupportedError).
class Crypto extends BaseCryptoBackend {
	public function new() {
		super();
	}
}
