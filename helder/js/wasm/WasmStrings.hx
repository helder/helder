package helder.js.wasm;

import helder.js.wasm.WasmGc;
import helder.js.wasm.WasmTypes;

// The js-string built-in functions a module may import ("wasm:js-string")
class WasmStrings {
	static var made:Null<Map<String, FuncType>> = null;

	public static function type(name:String):Null<FuncType> {
		if (made == null) {
			var i = WasmTypes.I32, s = WasmTypes.EXTERNREF, out = s | WasmTypes.NONNULL;
			var array:FuncType = {params: [], results: [], kind: WasmTypes.ARRAY, fields: [WasmTypes.I16], muts: [true]};
			var codes = WasmGc.canonical([array])[0].ref() & ~WasmTypes.NONNULL;
			made = [
				"test" => WasmGc.func([s], [i]),
				"cast" => WasmGc.func([s], [out]),
				"fromCharCodeArray" => WasmGc.func([codes, i, i], [out]),
				"intoCharCodeArray" => WasmGc.func([s, codes, i], [i]),
				"fromCharCode" => WasmGc.func([i], [out]),
				"fromCodePoint" => WasmGc.func([i], [out]),
				"charCodeAt" => WasmGc.func([s, i], [i]),
				"codePointAt" => WasmGc.func([s, i], [i]),
				"length" => WasmGc.func([s], [i]),
				"concat" => WasmGc.func([s, s], [out]),
				"substring" => WasmGc.func([s, i, i], [out]),
				"equals" => WasmGc.func([s, s], [i]),
				"compare" => WasmGc.func([s, s], [i])
			];
		}
		return made.get(name);
	}

	static function trap(message:String):Dynamic
		throw new WasmError("runtime", message);

	static function text(v:Dynamic):String
		return Std.isOfType(v, String) ? v : trap("not a string");

	static function codes(v:Dynamic):WasmObject
		return v == null ? trap("null array reference") : cast WasmGc.inside(v);

	// (an i32 as JavaScript's number, read unsigned)
	static function index(v:Dynamic):Float {
		var n:Float = v;
		return n < 0 ? n + 4294967296.0 : n;
	}

	static function at(v:Dynamic, length:Int):Int {
		var n = index(v);
		return n >= length ? trap("string index out of bounds") : Std.int(n);
	}

	public static function call(name:String, a:Array<Dynamic>):Dynamic {
		var first:Dynamic = a[0];
		return switch name {
			case "test": Std.isOfType(first, String) ? 1.0 : 0.0;
			case "cast": text(first);
			case "fromCharCodeArray":
				var from = codes(first), start = index(a[1]), end = index(a[2]);
				if (start > end || end > from.length) trap("array index out of bounds");
				var out = new StringBuf();
				for (i in Std.int(start)...Std.int(end)) out.addChar(from.nums[i].toInt());
				out.toString();
			case "intoCharCodeArray":
				var s = text(first), to = codes(a[1]), start = index(a[2]);
				if (start + s.length > to.length) trap("array index out of bounds");
				for (i in 0...s.length) to.nums[Std.int(start) + i] = (StringTools.fastCodeAt(s, i) : hxmc.I64);
				(s.length : Float);
			case "fromCharCode": String.fromCharCode(Std.int(first) & 0xFFFF);
			case "fromCodePoint":
				if (index(first) > 0x10FFFF) trap("invalid code point");
				String.fromCharCode(Std.int(first));
			case "charCodeAt":
				var s = text(first);
				(StringTools.fastCodeAt(s, at(a[1], s.length)) : Float);
			case "codePointAt":
				var s = text(first), i = at(a[1], s.length), c = StringTools.fastCodeAt(s, i);
				var d = c >= 0xD800 && c < 0xDC00 && i + 1 < s.length ? StringTools.fastCodeAt(s, i + 1) : 0;
				(d >= 0xDC00 && d < 0xE000 ? ((c - 0xD800) << 10) + d - 0xDC00 + 0x10000 : c : Float);
			case "length": (text(first).length : Float);
			case "concat": text(first) + text(a[1]);
			case "substring":
				var s = text(first), start = index(a[1]), end = Math.min(index(a[2]), s.length);
				start >= end ? "" : s.substring(Std.int(start), Std.int(end));
			case "equals":
				var p = first == null ? null : text(first), q = a[1] == null ? null : text(a[1]);
				p == q ? 1.0 : 0.0;
			case _: // compare
				var p = text(first), q = text(a[1]);
				p == q ? 0.0 : p < q ? -1.0 : 1.0;
		}
	}
}
