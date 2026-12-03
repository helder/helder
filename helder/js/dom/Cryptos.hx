package helder.js.dom;

import helder.js.Builtins;
import helder.js.Lib.*;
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
		Builtins.installWebGlobals();
		Builtins.installPromise();
		Builtins.installBuffers();
		Builtins.installTypedArrays();
		WebBind.iface("CryptoKey", null, CryptoKey);
		var subtleProto = WebBind.iface("SubtleCrypto", null, SubtleCrypto);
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
