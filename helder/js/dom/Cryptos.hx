package helder.js.dom;

import haxe.io.Bytes;
import helder.js.Buffers.JsBuffer;
import helder.js.Buffers.JsDataView;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values.JsObject;
import helder.js.WebGlobals;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.crypto.CryptoKey;
import helder.web.crypto.SubtleCrypto;

// Web Cryptography API's crypto.subtle, SubtleCrypto, and CryptoKey, made from
// helder.web.crypto via WebBind and installed lazily in its own group so
// programs using only crypto.getRandomValues / crypto.randomUUID link none of it.
@:access(helder.js.Builtins)
class Cryptos {
	static final ALGO_SCALAR_FIELDS = ["name", "hash", "namedCurve", "modulusLength", "length", "tagLength", "saltLength", "iterations", "outputLength", "public"];
	static final ALGO_BINARY_FIELDS = ["iv", "counter", "additionalData", "label", "salt", "info", "publicExponent", "customization", "functionName", "context", "secret", "nonce"];

	static function isDetachedBufferSource(v:Dynamic):Bool {
		if (Std.isOfType(v, JsBuffer)) return (v : JsBuffer).data == null;
		if (Std.isOfType(v, JsTypedArray)) return (v : JsTypedArray).buffer.data == null;
		if (Std.isOfType(v, JsDataView)) return (v : JsDataView).buffer.data == null;
		return false;
	}

	static function sanitizeBufferSource(v:Dynamic):Dynamic {
		if (isDetachedBufferSource(v)) return TypedArrays.ofBytes(Bytes.alloc(0));
		return v;
	}

	static function sanitizeAlgo(v:Dynamic):Dynamic {
		if (v == null || !Std.isOfType(v, JsObject) || Std.isOfType(v, JsBuffer) || Std.isOfType(v, JsTypedArray) || Std.isOfType(v, JsDataView)) return v;
		var copy = new JsObject(Builtins.ObjectProto);
		for (f in ALGO_SCALAR_FIELDS) {
			if (has(v, f)) {
				var fv = get(v, f);
				if (f == "hash" && fv != null && Std.isOfType(fv, JsObject)) fv = sanitizeAlgo(fv);
				copy.setOwn(f, fv, 0);
			}
		}
		for (f in ALGO_BINARY_FIELDS) {
			if (has(v, f)) {
				var fv = get(v, f);
				copy.setOwn(f, sanitizeBufferSource(fv), 0);
			}
		}
		var names = (v : JsObject).ownNames();
		if (names != null) {
			for (k in names) {
				if (!copy.hasOwn(k)) copy.setOwn(k, sanitizeBufferSource(get(v, k)), 0);
			}
		}
		return copy;
	}

	static function wrapSubtleMethod(proto:JsObject, name:String, algoIndices:Array<Int>, bufIndices:Array<Int>):Void {
		var orig = proto.getOwn(name);
		if (orig == null || orig == undef()) return;
		var fnLen:Dynamic = get(orig, "length");
		var arity = Std.isOfType(fnLen, Int) || Std.isOfType(fnLen, Float) ? Std.int(fnLen) : 0;
		proto.setOwn(name, Builtins.nativeFunction(name, arity, (t, a, _) -> {
			try {
				var args = a.copy();
				if (name == "deriveBits" && args.length > 2 && args[2] != null && args[2] != undef()) {
					var f = num(args[2]);
					if (Math.isNaN(f) || !Math.isFinite(f)) throw Builtins.makeError("TypeError", "deriveBits length must be finite");
					var tr = f >= 0 ? Math.ffloor(f) : Math.fceil(f);
					if (tr < 0 || tr > 4294967295.0) throw Builtins.makeError("TypeError", "deriveBits length out of range");
					args[2] = tr;
				}
				for (idx in algoIndices) if (idx < args.length) args[idx] = sanitizeAlgo(args[idx]);
				for (idx in bufIndices) if (idx < args.length) args[idx] = sanitizeBufferSource(args[idx]);
				return call(orig, t, args);
			} catch (e:Dynamic) {
				Builtins.installPromise();
				var p = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
				helder.js.Promises.reject(p, Bind.toError(e));
				return p;
			}
		}), 0);
	}

	@:world.links("crypto.subtle")
	public static function setup() {
		Bind.errorMappers.push(e -> {
			if (!Std.isOfType(e, helder.web.crypto.CryptoError)) return null;
			var c:helder.web.crypto.CryptoError = cast e;
			if (c.name == "TypeError") return Builtins.makeError("TypeError", c.message);
			if (protos.exists("DOMException")) return wrap(new helder.engine.dom.DOMException(c.message, c.name));
			var err = Builtins.makeError("Error", c.message);
			put(err, "name", c.name);
			put(err, "code", (c.code : Float));
			return err;
		});
		WebGlobals.makeDomError = (name, message) -> {
			if (protos.exists("DOMException")) return wrap(new helder.engine.dom.DOMException(message, name));
			return null;
		};
		Builtins.installWebGlobals();
		Builtins.installPromise();
		Builtins.installBuffers();
		Builtins.installTypedArrays();
		// (algorithms and key data cross untyped: an interpreter's program has no lowering that sets this)
		helder.js.Interop.usePromises();
		helder.js.Interop.useTyped();
		var keyProto = WebBind.iface("CryptoKey", null, CryptoKey);
		// Cache CryptoKey.algorithm and CryptoKey.usages objects per W3C WebCrypto §13
		var origAlgoAcc:Dynamic = keyProto.getOwn("algorithm");
		if (Std.isOfType(origAlgoAcc, helder.js.Values.Accessor)) {
			var origAlgoGet = (origAlgoAcc : helder.js.Values.Accessor).getter;
			Builtins.getter(keyProto, "algorithm", t -> {
				var k:CryptoKey = Bind.self(t, CryptoKey);
				if (k.cachedAlgorithm == null) k.cachedAlgorithm = call(origAlgoGet, t, []);
				return k.cachedAlgorithm;
			});
		}
		var origUsagesAcc:Dynamic = keyProto.getOwn("usages");
		if (Std.isOfType(origUsagesAcc, helder.js.Values.Accessor)) {
			var origUsagesGet = (origUsagesAcc : helder.js.Values.Accessor).getter;
			Builtins.getter(keyProto, "usages", t -> {
				var k:CryptoKey = Bind.self(t, CryptoKey);
				if (k.cachedUsages == null) k.cachedUsages = call(origUsagesGet, t, []);
				return k.cachedUsages;
			});
		}

		var subtleProto = WebBind.iface("SubtleCrypto", null, SubtleCrypto);
		// Sanitize detached/transferred BufferSource arguments to empty 0-byte views per WebIDL
		wrapSubtleMethod(subtleProto, "digest", [0], [1]);
		wrapSubtleMethod(subtleProto, "encrypt", [0], [2]);
		wrapSubtleMethod(subtleProto, "decrypt", [0], [2]);
		wrapSubtleMethod(subtleProto, "sign", [0], [2]);
		wrapSubtleMethod(subtleProto, "verify", [0], [2, 3]);
		wrapSubtleMethod(subtleProto, "generateKey", [0], []);
		wrapSubtleMethod(subtleProto, "importKey", [2], [1]);
		wrapSubtleMethod(subtleProto, "deriveBits", [0], []);
		wrapSubtleMethod(subtleProto, "deriveKey", [0, 2], []);
		wrapSubtleMethod(subtleProto, "wrapKey", [3], []);
		wrapSubtleMethod(subtleProto, "unwrapKey", [3, 4], [1]);
		wrapSubtleMethod(subtleProto, "decapsulateBits", [0], [2]);
		wrapSubtleMethod(subtleProto, "decapsulateKey", [0, 3], [2]);
		subtleProto.setOwn("encapsulateBits", Builtins.nativeFunction("encapsulateBits", 2, (t, a, _) -> {
			var p = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
			try {
				var self:SubtleCrypto = Bind.self(t, SubtleCrypto);
				var alg = helder.js.Interop.toHaxe(sanitizeAlgo(a.length > 0 ? a[0] : null));
				var key:CryptoKey = Bind.self(a.length > 1 ? a[1] : null, CryptoKey);
				var res = self.encapsulateBits(alg, key);
				var out = new JsObject(Builtins.ObjectProto);
				out.setOwn("ciphertext", new JsBuffer(helder.js.Buffers.BufferProto, res.ciphertext, res.ciphertext.length, false), 0);
				out.setOwn("sharedKey", new JsBuffer(helder.js.Buffers.BufferProto, res.sharedKey, res.sharedKey.length, false), 0);
				helder.js.Promises.resolve(p, out);
			} catch (e:Dynamic) {
				helder.js.Promises.reject(p, Bind.toError(e));
			}
			return p;
		}), 0);
		subtleProto.setOwn("encapsulateKey", Builtins.nativeFunction("encapsulateKey", 5, (t, a, _) -> {
			var p = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
			try {
				var self:SubtleCrypto = Bind.self(t, SubtleCrypto);
				var alg = helder.js.Interop.toHaxe(sanitizeAlgo(a.length > 0 ? a[0] : null));
				var key:CryptoKey = Bind.self(a.length > 1 ? a[1] : null, CryptoKey);
				var sharedAlg = helder.js.Interop.toHaxe(sanitizeAlgo(a.length > 2 ? a[2] : null));
				var extractable = a.length > 3 ? bool(a[3]) : false;
				var usagesDyn:Dynamic = a.length > 4 ? helder.js.Interop.toHaxe(a[4]) : [];
				var usages:Array<String> = Std.isOfType(usagesDyn, Array) ? [for (u in (cast usagesDyn : Array<Dynamic>)) Std.string(u)] : [];
				var res = self.encapsulateKey(alg, key, sharedAlg, extractable, usages);
				var out = new JsObject(Builtins.ObjectProto);
				out.setOwn("ciphertext", new JsBuffer(helder.js.Buffers.BufferProto, res.ciphertext, res.ciphertext.length, false), 0);
				out.setOwn("sharedKey", wrap(res.sharedKey), 0);
				helder.js.Promises.resolve(p, out);
			} catch (e:Dynamic) {
				helder.js.Promises.reject(p, Bind.toError(e));
			}
			return p;
		}), 0);

		var subtleCtor:Dynamic = subtleProto.getOwn("constructor");
		if (Std.isOfType(subtleCtor, JsObject)) {
			(subtleCtor : JsObject).setOwn("supports", Builtins.nativeFunction("supports", 2, (_, a, _) -> {
				if (a.length < 2) return false;
				try {
					var op = str(a[0]);
					var alg = helder.js.Interop.toHaxe(sanitizeAlgo(a[1]));
					var extra:Dynamic = null;
					if (a.length > 2 && a[2] != null && a[2] != undef()) {
						var arg2 = a[2];
						if (Std.isOfType(arg2, JsObject) && !Std.isOfType(arg2, JsDom)) {
							extra = helder.js.Interop.toHaxe(sanitizeAlgo(arg2));
						} else {
							extra = helder.js.Interop.toHaxe(arg2);
						}
					}
					return SubtleCrypto.supports(op, alg, extra);
				} catch (_:Dynamic) {
					return false;
				}
			}), 0);
		}

		var subtle = SubtleCrypto.instance;
		var subtleJs = subtle.script ?? (subtle.script = new JsDom(subtleProto, subtle));
		var c = WebGlobals.crypto;
		if (c != null) {
			Builtins.getter(c, "subtle", t -> {
				if (t != c) return error("TypeError", "Incompatible Crypto receiver");
				return subtleJs;
			});
		}
		Builtins.publish();
	}
}
