package helder.js;

import haxe.io.Bytes;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Lib.*;

private typedef Decoded = {read:Int, bytes:Array<Int>, failed:Bool};

// Uint8Array's base64 and hex: toBase64, toHex, fromBase64, fromHex, setFromBase64, setFromHex.
@:access(helder.js.Builtins)
@:access(helder.js.TypedArrays)
class Base64Arrays {
	static inline var DIGITS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";

	public static function setup(ctor:helder.js.Values.JsFunction, proto:helder.js.Values.JsObject):Void {
		Named.only("fromBase64", Builtins.method(ctor, "fromBase64", 1, (_, a, _) -> whole(base64(text(a), arg(a, 1), -1))));
		Named.only("fromHex", Builtins.method(ctor, "fromHex", 1, (_, a, _) -> whole(hex(text(a), -1))));
		Named.only("setFromBase64", Builtins.method(proto, "setFromBase64", 1, (t, a, _) -> {
			self(t);
			return into(t, text(a), arg(a, 1), true);
		}));
		Named.only("setFromHex", Builtins.method(proto, "setFromHex", 1, (t, a, _) -> {
			self(t);
			return into(t, text(a), undef(), false);
		}));
		Named.only("toBase64", Builtins.method(proto, "toBase64", 0, (t, a, _) -> {
			self(t);
			var o = options(arg(a, 0)), digits = alphabet(o), bare = o != null && Seed.truth(get(o, "omitPadding"));
			var b = valid(t), n = b.length, out = new StringBuf(), i = 0;
			while (i < n) {
				var v = b.get(i) << 16 | (i + 1 < n ? b.get(i + 1) << 8 : 0) | (i + 2 < n ? b.get(i + 2) : 0);
				for (k in 0...4) {
					if (i + k <= n) out.add(digits.charAt((v >> (18 - 6 * k)) & 63));
					else if (!bare) out.add("=");
				}
				i += 3;
			}
			return out.toString();
		}));
		Named.only("toHex", Builtins.method(proto, "toHex", 0, (t, _, _) -> {
			self(t);
			return valid(t).toHex();
		}));
	}

	static function self(t:Dynamic):Void
		if (!Std.isOfType(t, JsTypedArray) || (t : JsTypedArray).kind != TypedArrays.UINT8) error("TypeError", "this is not a Uint8Array.");

	static function valid(t:JsTypedArray):Bytes return TypedArrays.valid(t).buffer.data.sub(t.offset, t.length());

	static function text(a:Array<Dynamic>):String return Std.isOfType(arg(a, 0), String) ? a[0] : error("TypeError", "The argument must be a string");

	static function options(v:Dynamic):Dynamic return same(v, undef()) ? null : isObject(v) ? v : error("TypeError", "The options must be an object");

	static function alphabet(o:Dynamic):String {
		var name = o == null ? undef() : get(o, "alphabet");
		if (same(name, undef()) || Std.isOfType(name, String) && name == "base64") return DIGITS + "+/";
		return Std.isOfType(name, String) && name == "base64url" ? DIGITS + "-_" : error("TypeError", "Invalid alphabet");
	}

	static function refuse(d:Decoded):Void if (d.failed) error("SyntaxError", "The string is not correctly encoded");

	static function whole(d:Decoded):Dynamic {
		refuse(d);
		return TypedArrays.of(TypedArrays.UINT8, d.bytes);
	}

	// (what was decoded before a mistake is written, then it throws)
	static function into(t:JsTypedArray, s:String, o:Dynamic, b64:Bool):Dynamic {
		var read = b64 ? base64(s, o, t) : hex(s, TypedArrays.valid(t).length());
		for (i in 0...read.bytes.length) TypedArrays.write(t, i, read.bytes[i]);
		refuse(read);
		return object(["read", "written"], [(read.read : Float), (read.bytes.length : Float)]);
	}

	static function hex(s:String, most:Int):Decoded {
		if (s.length % 2 != 0) return {read: 0, bytes: [], failed: true};
		var bytes:Array<Int> = [], i = 0;
		while (i < s.length && bytes.length != most) {
			var h = digit(s, i), l = digit(s, i + 1);
			if (h < 0 || l < 0) return {read: i, bytes: bytes, failed: true};
			bytes.push(h << 4 | l);
			i += 2;
		}
		return {read: i, bytes: bytes, failed: false};
	}

	static function digit(s:String, i:Int):Int {
		var c = StringTools.fastCodeAt(s, i);
		return c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;
	}

	// FromBase64 (target: the array to fill, whose length is read after the options; -1 for none)
	static function base64(s:String, given:Dynamic, target:Dynamic):Decoded {
		var o = options(given), digits = alphabet(o), last:Dynamic = o == null ? undef() : get(o, "lastChunkHandling");
		if (same(last, undef())) last = "loose";
		if (!Std.isOfType(last, String) || ["loose", "strict", "stop-before-partial"].indexOf(last) < 0) error("TypeError", "Invalid lastChunkHandling");
		var most = Std.isOfType(target, JsTypedArray) ? TypedArrays.valid(target).length() : -1;
		var bytes:Array<Int> = [], read = 0, chunk = 0, size = 0, i = 0;
		function end(failed:Bool):Decoded return {read: read, bytes: bytes, failed: failed};
		function space():Void while (i < s.length && [9, 10, 12, 13, 32].indexOf(StringTools.fastCodeAt(s, i)) >= 0) i++;
		// (a last chunk of two or three digits; strict: the bits it does not use zero)
		function partial(strict:Bool):Bool {
			if (strict && chunk & (size == 2 ? 15 : 3) != 0) return false;
			bytes.push(size == 2 ? chunk >> 4 : chunk >> 10);
			if (size == 3) bytes.push((chunk >> 2) & 255);
			return true;
		}
		if (most == 0) return end(false);
		while (true) {
			space();
			if (i == s.length) {
				if (size > 0) {
					if (last == "stop-before-partial") return end(false);
					if (last == "strict" || size == 1) return end(true);
					partial(false);
				}
				read = s.length;
				return end(false);
			}
			var c = s.charAt(i++);
			if (c == "=") {
				if (size < 2) return end(true);
				space();
				if (size == 2) {
					if (i == s.length) return end(last != "stop-before-partial");
					if (s.charAt(i) == "=") {
						i++;
						space();
					} else return end(true);
				}
				if (i < s.length || !partial(last == "strict")) return end(true);
				read = s.length;
				return end(false);
			}
			var d = digits.indexOf(c);
			if (d < 0) return end(true);
			// (no room for what the chunk would give: as far as the one before it)
			var room = most - bytes.length;
			if (most >= 0 && (room == 1 && size == 2 || room == 2 && size == 3)) return end(false);
			chunk = chunk << 6 | d;
			if (++size < 4) continue;
			for (by in [16, 8, 0]) bytes.push((chunk >> by) & 255);
			chunk = size = 0;
			read = i;
			if (bytes.length == most) return end(false);
		}
	}
}
