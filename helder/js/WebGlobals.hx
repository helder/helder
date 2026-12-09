package helder.js;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.url.Url;
import helder.web.crypto.Entropy;
import helder.web.encoding.EncodingError;
import helder.web.encoding.LegacyEncoder;
import helder.web.encoding.TextDecoder as WebTextDecoder;
import helder.web.encoding.TextEncoder as WebTextEncoder;
import helder.js.Buffers.JsBuffer;
import helder.js.Buffers.JsDataView;
import helder.js.Lib.*;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;

private class JsTextEncoder extends JsObject {}

private class JsTextDecoder extends JsObject {
	public final decoder:WebTextDecoder;

	public function new(proto:JsObject, decoder:WebTextDecoder) {
		super(proto);
		this.decoder = decoder;
	}
}

@:access(helder.js.Builtins)
class WebGlobals {
	public static var crypto:Null<JsObject> = null;
	// (the steps of a ms performance.now counts: 10, HR-Time's 0.1 ms, a browser's guard against timing attacks;
	// 0 the clock's own, for programs that only run what their user chose, as node's: apps/js)
	public static var clockSteps = 10.0;
	public static var makeDomError:Null<(String, String) -> Dynamic> = null;
	static final webEncoder = new WebTextEncoder();

	public static function setup():Void {
		Url.encodeQuery = LegacyEncoder.encodeQuery;
		var encoder = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("TextEncoder", 0, encoder, (_, _, nt) -> {
			if (nt == undef()) return error("TypeError", "TextEncoder requires 'new'");
			return new JsTextEncoder(protoFrom(nt, encoder));
		});
		encoder.setOwn(Symbols.toStringTag, "TextEncoder", Attr.HIDDEN | Attr.READONLY);
		Builtins.getter(encoder, "encoding", t -> {
			checkEncoder(t);
			return "utf-8";
		});
		Builtins.fixed(encoder, "encode", 0, (t, source, _, _) -> {
			checkEncoder(t);
			return TypedArrays.ofBytes(webEncoder.encode(source == undef() ? "" : Seed.text(source)));
		});
		Builtins.method(encoder, "encodeInto", 2, (t, a, _) -> {
			checkEncoder(t);
			if (a.length < 2) return error("TypeError", "TextEncoder.encodeInto requires a source and destination");
			var s = Seed.text(a[0]), dest = a[1];
			if (!Std.isOfType(dest, JsTypedArray) || (dest : JsTypedArray).kind != TypedArrays.UINT8)
				return error("TypeError", "TextEncoder.encodeInto requires a Uint8Array destination");
			var arr:JsTypedArray = dest;
			var cap = arr.length();
			var res = cap > 0 ? webEncoder.encodeInto(s, arr.bytes(), arr.offset, cap) : {read: 0, written: 0};
			var result = new JsObject(Builtins.ObjectProto);
			result.setOwn("read", (res.read : Float), 0);
			result.setOwn("written", (res.written : Float), 0);
			return result;
		});

		var decoder = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("TextDecoder", 0, decoder, (_, a, nt) -> {
			if (nt == undef()) return error("TypeError", "TextDecoder requires 'new'");
			var label = arg(a, 0);
			var name = label == undef() ? "utf-8" : Seed.text(label);
			var opts = dictionary(arg(a, 1));
			var fatal = option(opts, "fatal"), ignoreBOM = option(opts, "ignoreBOM");
			var dec = try new WebTextDecoder(name, {fatal: fatal, ignoreBOM: ignoreBOM}) catch (e:EncodingError) return error(e.name, e.message);
			return new JsTextDecoder(protoFrom(nt, decoder), dec);
		});
		decoder.setOwn(Symbols.toStringTag, "TextDecoder", Attr.HIDDEN | Attr.READONLY);
		Builtins.getter(decoder, "encoding", t -> checkDecoder(t).decoder.encoding);
		Builtins.getter(decoder, "fatal", t -> checkDecoder(t).decoder.fatal);
		Builtins.getter(decoder, "ignoreBOM", t -> checkDecoder(t).decoder.ignoreBOM);
		Builtins.fixed(decoder, "decode", 0, (t, source:Dynamic, opts, _) -> {
			var d = checkDecoder(t);
			if (source != undef() && !Std.isOfType(source, JsTypedArray) && !Std.isOfType(source, JsDataView) && !Std.isOfType(source, JsBuffer))
				return error("TypeError", "TextDecoder.decode requires an ArrayBuffer or a view");
			var stream = option(dictionary(opts), "stream");
			var bytes:Null<Bytes> = null, offset = 0, length = 0;
			if (source != undef()) {
				if (Std.isOfType(source, JsBuffer)) {
					var b:JsBuffer = source;
					bytes = b.data;
					length = bytes == null ? 0 : bytes.length;
				} else if (Std.isOfType(source, JsTypedArray)) {
					var ta:JsTypedArray = source;
					var count = ta.length();
					if (count > 0) {
						bytes = ta.buffer.data;
						offset = ta.offset;
						length = count * TypedArrays.WIDTHS[ta.kind];
					}
				} else if (Std.isOfType(source, JsDataView)) {
					var v:JsDataView = source;
					if (v.buffer.data != null && v.offset <= v.buffer.length() && (v.size < 0 || v.offset + v.size <= v.buffer.length())) {
						bytes = v.buffer.data;
						offset = v.offset;
						length = v.size < 0 ? v.buffer.length() - v.offset : v.size;
					}
				}
			}
			return try d.decoder.decodeRange(bytes, offset, length, stream) catch (e:EncodingError) error(e.name, e.message);
		});

		var crypto = new JsObject(Builtins.ObjectProto);
		crypto.setOwn(Symbols.toStringTag, "Crypto", Attr.HIDDEN | Attr.READONLY);
		Builtins.fixed(crypto, "getRandomValues", 1, (t, dest, _, _) -> {
			if (t != crypto) return error("TypeError", "Incompatible Crypto receiver");
			return randomValues(dest);
		});
		Builtins.fixed(crypto, "randomUUID", 0, (t, _, _, _) -> {
			if (t != crypto) return error("TypeError", "Incompatible Crypto receiver");
			var b = Entropy.bytes(16);
			b.set(6, (b.get(6) & 0x0f) | 0x40);
			b.set(8, (b.get(8) & 0x3f) | 0x80);
			var h = b.toHex();
			return h.substr(0, 8) + "-" + h.substr(8, 4) + "-" + h.substr(12, 4) + "-" + h.substr(16, 4) + "-" + h.substr(20);
		});
		WebGlobals.crypto = crypto;
		Builtins.globals.set("crypto", crypto);

		// hxmc exposes its monotonic clock in seconds on native and WASI.
		// Coarsen to clockSteps (W3C HR-TIME §4.4) and clamp monotonic so start + (end - start)
		// never drops across a .xx5 toFixed(2) boundary.
		var performance = new JsObject(Builtins.ObjectProto), origin = hxmc.GcStats.now();
		var lastPerfNow = 0.0;
		inline function perfNow():Float {
			var raw = (hxmc.GcStats.now() - origin) * 1000.0, steps = clockSteps;
			var ms = steps > 0 ? Math.ffloor(raw * steps) / steps : raw;
			if (ms < lastPerfNow) ms = lastPerfNow else lastPerfNow = ms;
			return ms;
		}
		performance.setOwn(Symbols.toStringTag, "Performance", Attr.HIDDEN | Attr.READONLY);
		Builtins.fixed(performance, "now", 0, (t, _, _, _) -> {
			if (t != performance) return error("TypeError", "Incompatible Performance receiver");
			return perfNow();
		});
		// (User Timing: mark, measure and the timeline's entries)
		Timing.setup(performance, () -> perfNow());
		Builtins.globals.set("performance", performance);

		for (name in ["atob", "btoa"]) Builtins.globals.set(name, Builtins.native(name, 1, (_, a, _) -> {
			if (a.length == 0) return error("TypeError", name + " requires an argument");
			var s = Seed.text(a[0]);
			return name == "atob" ? fromBase64(s) : toBase64(s);
		}));
	}

	static function checkEncoder(t:Dynamic):Void {
		if (!Std.isOfType(t, JsTextEncoder)) error("TypeError", "Incompatible TextEncoder receiver");
	}

	static function checkDecoder(t:Dynamic):JsTextDecoder {
		if (!Std.isOfType(t, JsTextDecoder)) return error("TypeError", "Incompatible TextDecoder receiver");
		return t;
	}

	static function dictionary(v:Dynamic):Dynamic {
		if (v == null || v == undef()) return null;
		if (!isObject(v)) return error("TypeError", "Expected an options object");
		return v;
	}

	static function option(o:Dynamic, name:String):Bool return o != null && Seed.truth(get(o, name));

	static function randomValues(dest:Dynamic):Dynamic {
		if (!Std.isOfType(dest, JsTypedArray) || (dest : JsTypedArray).kind > TypedArrays.UINT32)
			return namedError("TypeMismatchError", "crypto.getRandomValues requires an integer typed array");
		var t:JsTypedArray = dest, length = t.length() * TypedArrays.WIDTHS[t.kind];
		if (length > 65536) return namedError("QuotaExceededError", "crypto.getRandomValues is limited to 65536 bytes");
		if (length > 0) t.bytes().blit(t.offset, Entropy.bytes(length), 0, length);
		return dest;
	}

	static function asciiSpace(c:Int):Bool return c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0c || c == 0x0d;

	static function fromBase64(s:String):String {
		var clean = new StringBuf();
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (!asciiSpace(c)) clean.addChar(c);
		}
		var input = clean.toString(), n = input.length;
		if (n > 0 && n % 4 == 0 && input.charCodeAt(n - 1) == 61) {
			n--;
			if (input.charCodeAt(n - 1) == 61) n--;
		}
		if (n % 4 == 1) return namedError("InvalidCharacterError", "Invalid base64 input");
		for (i in 0...n) {
			var c = StringTools.fastCodeAt(input, i);
			if (!(c >= 65 && c <= 90 || c >= 97 && c <= 122 || c >= 48 && c <= 57 || c == 43 || c == 47))
				return namedError("InvalidCharacterError", "Invalid base64 input");
		}
		var bytes = Base64.decode(input.substr(0, n), false), out = new StringBuf();
		for (i in 0...bytes.length) out.addChar(bytes.get(i));
		return out.toString();
	}

	static function toBase64(s:String):String {
		var bytes = Bytes.alloc(s.length);
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c > 255) return namedError("InvalidCharacterError", "btoa requires a Latin-1 string");
			bytes.set(i, c);
		}
		return Base64.encode(bytes);
	}

	static function namedError(name:String, message:String):Dynamic {
		if (makeDomError != null) {
			var domErr = makeDomError(name, message);
			if (domErr != null) throw domErr;
		}
		var e:JsObject = Builtins.makeError("Error", message);
		e.setOwn("name", name, Attr.HIDDEN);
		var code = switch name {
			case "InvalidCharacterError": 5;
			case "TypeMismatchError": 17;
			case "QuotaExceededError": 22;
			case _: 0;
		};
		e.setOwn("code", (code : Float), Attr.HIDDEN);
		throw e;
	}
}
