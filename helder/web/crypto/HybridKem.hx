package helder.web.crypto;

import haxe.io.Bytes;

@:structInit
private class HybridKemParams {
	public final mlKem:String;
	public final ekPqLen:Int;
	public final ctPqLen:Int;
	public final group:String; // "P-256", "P-384", or "X25519"
	public final ekTLen:Int;
	public final scalarLen:Int;
	public final nSeedT:Int;
	public final label:Bytes;
}

// Pure-Haxe Concrete Hybrid PQ/T KEMs (draft-irtf-cfrg-concrete-hybrid-kems-03):
// MLKEM768-P256, MLKEM768-X25519 (X-Wing), MLKEM1024-P384.
class HybridKem {
	static final LABEL_P256 = Bytes.ofString("MLKEM768-P256");
	static final LABEL_X25519 = Bytes.ofHex("5c2e2f2f5e5c"); // \.//^\
	static final LABEL_P384 = Bytes.ofString("MLKEM1024-P384");

	static final ORDER_P256 = Rsa.fromBytes(Bytes.ofHex("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"));
	static final ORDER_P384 = Rsa.fromBytes(Bytes.ofHex("ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973"));
	static final ZERO = Rsa.fromBytes(Bytes.ofHex("00"));

	static function params(name:String):HybridKemParams
		return switch name {
			case "MLKEM768-P256":
				{mlKem: "ML-KEM-768", ekPqLen: 1184, ctPqLen: 1088, group: "P-256", ekTLen: 65, scalarLen: 32, nSeedT: 128, label: LABEL_P256};
			case "MLKEM768-X25519":
				{mlKem: "ML-KEM-768", ekPqLen: 1184, ctPqLen: 1088, group: "X25519", ekTLen: 32, scalarLen: 32, nSeedT: 32, label: LABEL_X25519};
			case "MLKEM1024-P384":
				{mlKem: "ML-KEM-1024", ekPqLen: 1568, ctPqLen: 1568, group: "P-384", ekTLen: 97, scalarLen: 48, nSeedT: 192, label: LABEL_P384};
			case _:
				throw CryptoError.notSupported('Unsupported Hybrid KEM: "$name"');
		}

	static function randomEcScalar(group:String, seedT:Bytes, scalarLen:Int):Bytes {
		var order = group == "P-256" ? ORDER_P256 : ORDER_P384;
		var off = 0;
		while (off + scalarLen <= seedT.length) {
			var cand = seedT.sub(off, scalarLen);
			var v = Rsa.fromBytes(cand);
			if (Rsa.cmp(v, ZERO) > 0 && Rsa.cmp(v, order) < 0) return cand;
			off += scalarLen;
		}
		throw CryptoError.operationError('Hybrid KEM $group scalar rejection sampling failed');
	}

	static function expandSeed(p:HybridKemParams, seed32:Bytes):{seedPq:Bytes, skT:Bytes, ekT:Bytes, ekPq:Bytes} {
		if (seed32.length != 32) throw CryptoError.dataError("Invalid Hybrid KEM seed length: expected 32");
		var expanded = Keccak.shake256(seed32, 64 + p.nSeedT);
		var seedPq = expanded.sub(0, 64);
		var seedT = expanded.sub(64, p.nSeedT);
		var ekPq = MlKem.publicFromSeed(p.mlKem, seedPq);
		var skT:Bytes;
		var ekT:Bytes;
		if (p.group == "X25519") {
			skT = seedT;
			ekT = Curve25519.x25519PublicFromPrivate(skT);
		} else {
			skT = randomEcScalar(p.group, seedT, p.scalarLen);
			ekT = KeyFormat.ecPublicFromPrivate(p.group, skT);
		}
		return {seedPq: seedPq, skT: skT, ekT: ekT, ekPq: ekPq};
	}

	static function concat(a:Bytes, b:Bytes):Bytes {
		var out = Bytes.alloc(a.length + b.length);
		out.blit(0, a, 0, a.length);
		out.blit(a.length, b, 0, b.length);
		return out;
	}

	public static function validatePublicKey(name:String, ek:Bytes):Void {
		var p = params(name);
		if (ek.length != p.ekPqLen + p.ekTLen)
			throw CryptoError.dataError('Invalid $name public key length: expected ${p.ekPqLen + p.ekTLen}');
		MlKem.validatePublicKey(p.mlKem, ek.sub(0, p.ekPqLen));
		if (p.group != "X25519") {
			var ekT = ek.sub(p.ekPqLen, p.ekTLen);
			if (ekT.get(0) != 4) throw CryptoError.dataError('$name traditional public key must be uncompressed');
			KeyFormat.ecDecodePoint(p.group, ekT);
		}
	}

	public static function publicFromSeed(name:String, seed32:Bytes):Bytes {
		var p = params(name);
		var ex = expandSeed(p, seed32);
		return concat(ex.ekPq, ex.ekT);
	}

	public static function generate(name:String):{publicKey:Bytes, privateKey:Bytes} {
		var seed = Entropy.bytes(32);
		return {publicKey: publicFromSeed(name, seed), privateKey: seed};
	}

	public static function encapsulate(name:String, ek:Bytes, backend:CryptoBackend):{ciphertext:Bytes, sharedKey:Bytes} {
		var p = params(name);
		if (ek.length != p.ekPqLen + p.ekTLen) throw CryptoError.operationError('Invalid $name public key length');
		var ekPq = ek.sub(0, p.ekPqLen);
		var ekT = ek.sub(p.ekPqLen, p.ekTLen);
		var pq = MlKem.encapsulate(p.mlKem, ekPq);
		var ctT:Bytes;
		var ssT:Bytes;
		if (p.group == "X25519") {
			var eph = Curve25519.x25519Generate();
			ctT = eph.publicKey;
			ssT = Curve25519.x25519Derive(eph.privateKey, ekT);
		} else {
			if (ekT.get(0) != 4) throw CryptoError.operationError('$name traditional public key must be uncompressed');
			var eph = backend.ecGenerate(p.group);
			ctT = eph.publicKey;
			ssT = backend.ecdhDerive(p.group, eph.privateKey, ekT);
		}
		var ct = concat(pq.ciphertext, ctT);
		var ss = Keccak.sponge(136, 0x06, [pq.sharedKey, ssT, ctT, ekT, p.label], 32);
		return {ciphertext: ct, sharedKey: ss};
	}

	public static function decapsulate(name:String, seed32:Bytes, ct:Bytes, backend:CryptoBackend):Bytes {
		var p = params(name);
		if (seed32.length != 32) throw CryptoError.operationError('Invalid $name private seed length');
		if (ct.length != p.ctPqLen + p.ekTLen)
			throw CryptoError.operationError('Invalid $name ciphertext length: expected ${p.ctPqLen + p.ekTLen}');
		var ex = expandSeed(p, seed32);
		var ctPq = ct.sub(0, p.ctPqLen);
		var ctT = ct.sub(p.ctPqLen, p.ekTLen);
		var ssPq = MlKem.decapsulate(p.mlKem, ex.seedPq, ctPq);
		var ssT:Bytes;
		if (p.group == "X25519") {
			ssT = Curve25519.x25519Derive(ex.skT, ctT);
		} else {
			if (ctT.get(0) != 4) throw CryptoError.operationError('$name traditional ciphertext must be uncompressed');
			KeyFormat.ecDecodePoint(p.group, ctT);
			var x963Priv = concat(ex.ekT, ex.skT);
			ssT = backend.ecdhDerive(p.group, x963Priv, ctT);
		}
		return Keccak.sponge(136, 0x06, [ssPq, ssT, ctT, ex.ekT, p.label], 32);
	}
}
