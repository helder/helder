package helder.platform.web;

import helder.web.crypto.CryptoBackend;

// Web/WASM WebCrypto backend stub (throws NotSupportedError on synchronous
// WASI/wasm host until async browser crypto.subtle bridge is wired).
class Crypto extends BaseCryptoBackend {
	public function new() {
		super();
	}
}
