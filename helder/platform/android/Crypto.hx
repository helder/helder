package helder.platform.android;

import helder.web.crypto.CryptoBackend;

// Android WebCrypto backend stub (throws NotSupportedError until wired to
// javax.crypto / Android KeyStore via JNI).
class Crypto extends BaseCryptoBackend {
	public function new() {
		super();
	}
}
