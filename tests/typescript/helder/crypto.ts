// Web Cryptography API (crypto.subtle): digest, HMAC, AES-GCM, AES-CBC, PBKDF2,
// HKDF, ECDSA, ECDH, RSA-OAEP, JWK import/export, and NotSupportedError rejection.
function hex(buf: ArrayBuffer): string {
	return Array.from(new Uint8Array(buf), b => b.toString(16).padStart(2, "0")).join("");
}

function bytesOf(hexStr: string): Uint8Array<ArrayBuffer> {
	const out = new Uint8Array(hexStr.length / 2);
	for (let i = 0; i < out.length; i++) out[i] = parseInt(hexStr.slice(i * 2, i * 2 + 2), 16);
	return out;
}

async function errorName(p: Promise<unknown>): Promise<string> {
	try {
		await p;
		return "none";
	} catch (e: any) {
		return String(e?.name);
	}
}

async function testDigestAndHmac(enc: TextEncoder) {
	console.log("iface", crypto.subtle instanceof SubtleCrypto);

	// SHA-256 digest
	const hash = await crypto.subtle.digest("SHA-256", enc.encode("abc"));
	console.log("sha256", hash instanceof ArrayBuffer, hex(hash));

	// HMAC RFC 4231
	const hmacKey = await crypto.subtle.importKey(
		"raw",
		enc.encode("Jefe"),
		{ name: "HMAC", hash: "SHA-256" },
		true,
		["sign", "verify"],
	);
	const msg = enc.encode("what do ya want for nothing?");
	const mac = await crypto.subtle.sign("HMAC", hmacKey, msg);
	const macOk = await crypto.subtle.verify("HMAC", hmacKey, mac, msg);
	const macBad = await crypto.subtle.verify("HMAC", hmacKey, mac, enc.encode("nope"));
	console.log("hmac", hmacKey instanceof CryptoKey, hmacKey.type, hmacKey.extractable, hmacKey.algorithm.name, mac instanceof ArrayBuffer, hex(mac), macOk, macBad);
}

async function testAes(enc: TextEncoder, dec: TextDecoder) {
	// AES-GCM generateKey / encrypt / decrypt + tamper rejection
	const gcmKey = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt"]);
	const iv = bytesOf("000102030405060708090a0b");
	const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, gcmKey, enc.encode("secret message"));
	const pt = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, gcmKey, ct);
	const tampered = new Uint8Array(ct.slice(0));
	tampered[tampered.length - 1] ^= 1;
	const tamperErr = await errorName(crypto.subtle.decrypt({ name: "AES-GCM", iv }, gcmKey, tampered));
	console.log("aes-gcm", dec.decode(pt), tamperErr);

	// AES-CBC round-trip
	const cbcKey = await crypto.subtle.importKey("raw", bytesOf("2b7e151628aed2a6abf7158809cf4f3c"), "AES-CBC", false, ["encrypt", "decrypt"]);
	const cbcIv = bytesOf("000102030405060708090a0b0c0d0e0f");
	const cbcCt = await crypto.subtle.encrypt({ name: "AES-CBC", iv: cbcIv }, cbcKey, enc.encode("hello cbc"));
	const cbcPt = await crypto.subtle.decrypt({ name: "AES-CBC", iv: cbcIv }, cbcKey, cbcCt);
	const nonExtErr = await errorName(crypto.subtle.exportKey("raw", cbcKey));
	console.log("aes-cbc", dec.decode(cbcPt), nonExtErr);
}

async function testKdf(enc: TextEncoder) {
	// PBKDF2 & HKDF
	const pw = await crypto.subtle.importKey("raw", enc.encode("password"), "PBKDF2", false, ["deriveBits"]);
	const pbkdf = await crypto.subtle.deriveBits({ name: "PBKDF2", salt: enc.encode("salt"), iterations: 1, hash: "SHA-256" }, pw, 256);
	const ikm = await crypto.subtle.importKey("raw", bytesOf("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"), "HKDF", false, ["deriveBits"]);
	const hkdf = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: bytesOf("000102030405060708090a0b0c"), info: bytesOf("f0f1f2f3f4f5f6f7f8f9") }, ikm, 42 * 8);
	console.log("kdf", hex(pbkdf), hex(hkdf));
}

async function testEc(enc: TextEncoder) {
	// ECDSA P-256 + JWK export/import
	const ecPair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
	const ecSig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, ecPair.privateKey, enc.encode("ecdsa data"));
	const ecJwk = await crypto.subtle.exportKey("jwk", ecPair.publicKey);
	const ecPub = await crypto.subtle.importKey("jwk", ecJwk, { name: "ECDSA", namedCurve: "P-256" }, true, ["verify"]);
	const ecOk = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, ecPub, ecSig, enc.encode("ecdsa data"));
	console.log("ecdsa", ecPair.publicKey instanceof CryptoKey, ecSig.byteLength, ecJwk.kty, ecJwk.crv, ecOk);

	// ECDH P-256 shared secret
	const a = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
	const b = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
	const sA = await crypto.subtle.deriveBits({ name: "ECDH", public: b.publicKey }, a.privateKey, 256);
	const sB = await crypto.subtle.deriveBits({ name: "ECDH", public: a.publicKey }, b.privateKey, 256);
	console.log("ecdh", sA.byteLength, hex(sA) === hex(sB));
}

async function testRsaAndErrors(enc: TextEncoder, dec: TextDecoder) {
	// RSA-OAEP 2048
	const rsa = await crypto.subtle.generateKey(
		{ name: "RSA-OAEP", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
		true,
		["encrypt", "decrypt"],
	);
	const rsaCt = await crypto.subtle.encrypt({ name: "RSA-OAEP" }, rsa.publicKey, enc.encode("rsa-oaep ok"));
	const rsaPt = await crypto.subtle.decrypt({ name: "RSA-OAEP" }, rsa.privateKey, rsaCt);
	console.log("rsa-oaep", dec.decode(rsaPt));

	// NotSupportedError
	const md5Err = await errorName(crypto.subtle.digest("MD5", enc.encode("abc")));
	console.log("errors", md5Err);
}

async function main() {
	const enc = new TextEncoder();
	const dec = new TextDecoder();
	await testDigestAndHmac(enc);
	await testAes(enc, dec);
	await testKdf(enc);
	await testEc(enc);
	await testRsaAndErrors(enc, dec);
}

main();
