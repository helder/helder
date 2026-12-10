package helder.js;

import helder.js.Values;
import helder.js.Symbols.JsSymbol;
import helder.js.Lib.*;
import helder.js.Builtins.*;
import helder.js.Objects.*;
import helder.js.Arrays.*;
import helder.js.Strings.*;
import helder.js.Collections.*;

// The global object's functions and namespaces: globalThis, Math, Reflect, the URI functions, structuredClone, template objects, the test harness's globals.
@:access(helder.js.Builtins)
@:access(helder.js.Objects)
@:access(helder.js.Arrays)
@:access(helder.js.Strings)
@:access(helder.js.Collections)
class Globals {
	public static function templateObject(cooked:Array<Dynamic>, raw:Array<Dynamic>):Dynamic {
		var r = array(raw);
		integrity(r, true);
		var a:JsArray = cast array(cooked);
		a.setOwn("raw", r, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		integrity(a, true);
		return a;
	}

	// Pluggable DOM hooks installed by Messages.setup() when the DOM is present.
	public static var makeDomError:Null<(String, String) -> Dynamic> = null;
	public static var cloneHost:Null<(Dynamic, haxe.ds.ObjectMap<Dynamic, Dynamic>, Null<haxe.ds.ObjectMap<Dynamic, Dynamic>>) -> Dynamic> = null;
	public static var prepareTransfer:Null<(Dynamic, haxe.ds.ObjectMap<Dynamic, Dynamic>, Dynamic, Array<Dynamic>) -> Null<() -> Void>> = null;

	static function dataCloneError(msg:String):Dynamic {
		if (makeDomError != null) throw makeDomError("DataCloneError", msg);
		return error("DataCloneError", msg);
	}

	// structuredClone: plain data, arrays, ArrayBuffer/TypedArray/DataView (with transfer), Map/Set, Date, RegExp and errors; shared and cyclic references kept.
	static function cloneWithTransfer(v:Dynamic, ?transfer:Array<Dynamic>):Dynamic
		return cloneForMessage(v, transfer, null).value;

	public static var realmBaseUrl:Null<() -> Null<String>> = null;

	public static function cloneForMessage(v:Dynamic, ?transfer:Array<Dynamic>, ?sourcePort:Dynamic):{value:Dynamic, ports:Array<Dynamic>} {
		var transferMap:Null<haxe.ds.ObjectMap<Dynamic, Dynamic>> = null;
		var commits:Null<Array<() -> Void>> = null;
		var ports:Array<Dynamic> = [];
		if (transfer != null && transfer.length > 0) {
			transferMap = new haxe.ds.ObjectMap();
			commits = [];
			for (item in transfer) {
				if (item == null || !isObject(item)) error("TypeError", "Failed to convert value to 'object'.");
				if (transferMap.exists(item)) dataCloneError("Duplicate transferable object.");
				if (Std.isOfType(item, Buffers.JsBuffer)) {
					var b:Buffers.JsBuffer = cast item;
					if (b.data == null) dataCloneError("Cannot transfer a detached ArrayBuffer.");
					var moved = new Buffers.JsBuffer(b.proto, b.data, b.maximum, b.resizable);
					transferMap.set(b, moved);
					commits.push(() -> b.data = null);
				} else if (prepareTransfer != null) {
					var commit = prepareTransfer(item, transferMap, sourcePort, ports);
					if (commit == null) dataCloneError("Transferable object is not transferable.");
					commits.push(commit);
				} else {
					dataCloneError("Transferable object is not transferable.");
				}
			}
		}
		var out = clone(v, new haxe.ds.ObjectMap(), transferMap);
		if (commits != null) for (fn in commits) fn();
		return {value: out, ports: ports};
	}

	static function clone(v:Dynamic, seen:haxe.ds.ObjectMap<Dynamic, Dynamic>, ?transferMap:haxe.ds.ObjectMap<Dynamic, Dynamic>):Dynamic {
		if (Std.isOfType(v, Symbols.JsSymbol)) dataCloneError(Symbols.text(v) + " could not be cloned.");
		if (!isObject(v)) return v;
		if (seen.exists(v)) return seen.get(v);
		if (transferMap != null && transferMap.exists(v)) {
			var moved = transferMap.get(v);
			seen.set(v, moved);
			return moved;
		}
		if (Exotics.is(v)) dataCloneError("Proxy object could not be cloned.");
		if (Std.isOfType(v, JsFunction)) dataCloneError(Inspect.inspect(v) + " could not be cloned.");
		if (Std.isOfType(v, Promises.JsPromise)) dataCloneError("Promise could not be cloned.");
		if (Std.isOfType(v, Buffers.JsBuffer)) {
			var b:Buffers.JsBuffer = cast v;
			if (b.data == null) dataCloneError("Cannot clone a detached ArrayBuffer.");
			var copy = haxe.io.Bytes.alloc(b.data.length);
			if (b.data.length > 0) copy.blit(0, b.data, 0, b.data.length);
			var c = new Buffers.JsBuffer(b.proto, copy, b.maximum, b.resizable);
			seen.set(v, c);
			return c;
		}
		if (Std.isOfType(v, TypedArrays.JsTypedArray)) {
			var t:TypedArrays.JsTypedArray = cast v;
			var buf:Buffers.JsBuffer = clone(t.buffer, seen, transferMap);
			var c = new TypedArrays.JsTypedArray(t.proto, t.kind, buf, t.offset, t.count);
			seen.set(v, c);
			return c;
		}
		if (Std.isOfType(v, Buffers.JsDataView)) {
			var dv:Buffers.JsDataView = cast v;
			var buf:Buffers.JsBuffer = clone(dv.buffer, seen, transferMap);
			var c = new Buffers.JsDataView(dv.proto, buf, dv.offset, dv.size);
			seen.set(v, c);
			return c;
		}
		if (Std.isOfType(v, Dates.JsDate)) {
			var d = Dates.make((v : Dates.JsDate).time);
			seen.set(v, d);
			return d;
		}
		if (Regex.isRegExp(v)) {
			var r:Regex.JsRegExp = cast v;
			var c = Regex.compile(r.source, r.flags);
			seen.set(v, c);
			return c;
		}
		if (Std.isOfType(v, JsMap)) {
			var m:JsMap = cast v;
			var c = new JsMap(m.isSet ? SetProto : MapProto, m.isSet);
			seen.set(v, c);
			for (i in 0...m.keys.length) if (m.active[i]) mapPut(c, clone(m.keys[i], seen, transferMap), clone(m.values[i], seen, transferMap));
			return c;
		}
		if (Std.isOfType(v, JsArray)) {
			var a:JsArray = cast v;
			var c = new JsArray(ArrayProto);
			seen.set(v, c);
			c.length = a.length;
			for (k in keys(a)) defineOwn(c, k, clone(get(a, k), seen, transferMap));
			return c;
		}
		if (cloneHost != null) {
			var hosted = cloneHost(v, seen, transferMap);
			if (!same(hosted, undef())) return hosted;
		}
		var o:JsObject = v;
		if (o.hasOwn(Objects.PRIMITIVE)) {
			var prim = o.getOwn(Objects.PRIMITIVE);
			if (Std.isOfType(prim, Symbols.JsSymbol)) dataCloneError("Symbol object could not be cloned.");
			var boxed = new JsObject(o.proto);
			boxed.setOwn(Objects.PRIMITIVE, prim, Attr.HIDDEN);
			if (Std.isOfType(prim, String)) {
				var s:String = cast prim;
				boxed.setOwn("length", s.length, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
			}
			seen.set(v, boxed);
			return boxed;
		}
		var c = Std.isOfType(v, JsError) ? new JsError(o.proto) : new JsObject(ObjectProto);
		seen.set(v, c);
		if (Std.isOfType(v, JsError)) for (k in ["message", "name", "cause"]) if (o.hasOwn(k)) c.setOwn(k, clone(o.getOwn(k), seen, transferMap), Attr.HIDDEN);
		for (k in keys(o)) c.setOwn(k, clone(get(o, k), seen, transferMap));
		return c;
	}

	// encodeURI(Component): UTF-8 escapes for characters outside the unreserved set.
	static function encodeUri(s:String, keep:String):String {
		var out = new StringBuf();
		var i = 0;
		while (i < s.length) {
			var c = s.charCodeAt(i);
			if (c < 128 && (c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || keep.indexOf(String.fromCharCode(c)) >= 0)) {
				out.addChar(c);
				i++;
				continue;
			}
			var cp = c;
			if (c >= 0xdc00 && c <= 0xdfff) error("URIError", "URI malformed");
			if (c >= 0xd800 && c <= 0xdbff) {
				var d = i + 1 < s.length ? s.charCodeAt(i + 1) : 0;
				if (d < 0xdc00 || d > 0xdfff) error("URIError", "URI malformed");
				cp = (c - 0xd800) * 1024 + (d - 0xdc00) + 0x10000;
				i++;
			}
			i++;
			var bytes = cp < 0x80 ? [cp] : cp < 0x800 ? [0xc0 | (cp >> 6), 0x80 | (cp & 63)] : cp < 0x10000 ? [0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63)] : [0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63)];
			for (b in bytes) out.add("%" + StringTools.hex(b, 2));
		}
		return out.toString();
	}

	static function decodeUri(s:String, reserved:String):String {
		var out = new StringBuf();
		var i = 0;
		function hexAt(k:Int):Int {
			if (k + 2 >= s.length + 0 && k + 2 > s.length) return -1;
			var h = s.substr(k + 1, 2);
			if (h.length < 2 || s.charAt(k) != "%") return -1;
			var v = 0;
			for (j in 0...2) {
				var c = h.charCodeAt(j);
				var d = c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;
				if (d < 0) return -1;
				v = v * 16 + d;
			}
			return v;
		}
		while (i < s.length) {
			var c = s.charAt(i);
			if (c != "%") {
				out.add(c);
				i++;
				continue;
			}
			var b = hexAt(i);
			if (b < 0) error("URIError", "URI malformed");
			if (b < 0x80) {
				var ch = String.fromCharCode(b);
				out.add(reserved.indexOf(ch) >= 0 ? s.substr(i, 3) : ch);
				i += 3;
				continue;
			}
			var n = b >= 0xf0 ? 4 : b >= 0xe0 ? 3 : b >= 0xc0 ? 2 : 0;
			if (n == 0) error("URIError", "URI malformed");
			var cp = b & (0xff >> (n + 1));
			var start = i;
			i += 3;
			for (_ in 1...n) {
				var x = hexAt(i);
				if (x < 0 || x & 0xc0 != 0x80) error("URIError", "URI malformed");
				cp = (cp << 6) | (x & 63);
				i += 3;
			}
			if (cp > 0x10ffff || cp >= 0xd800 && cp <= 0xdfff || n == 2 && cp < 0x80 || n == 3 && cp < 0x800 || n == 4 && cp < 0x10000) error("URIError", "URI malformed");
			if (cp < 0x10000) out.addChar(cp); else {
				cp -= 0x10000;
				out.addChar(0xd800 + (cp >> 10));
				out.addChar(0xdc00 + (cp & 1023));
			}
		}
		return out.toString();
	}

	// Annex B.2.1.1 escape(string): percent-encode UTF-16 code units outside A-Za-z0-9@*_+-./
	static function escapeString(s:String):String {
		var out = new StringBuf();
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			if (c < 128 && (c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122
				|| c == 64 || c == 42 || c == 95 || c == 43 || c == 45 || c == 46 || c == 47)) {
				out.addChar(c);
			} else if (c < 256) {
				out.add("%");
				out.add(StringTools.hex(c, 2));
			} else {
				out.add("%u");
				out.add(StringTools.hex(c, 4));
			}
		}
		return out.toString();
	}

	// Annex B.2.1.2 unescape(string): decode %XX and %uXXXX, leaving invalid escapes verbatim
	static function unescapeString(s:String):String {
		var out = new StringBuf();
		var len = s.length;
		var i = 0;
		inline function hexDigit(c:Int):Int {
			return c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;
		}
		while (i < len) {
			var c = s.charCodeAt(i);
			if (c == 37) {
				if (i + 6 <= len && s.charCodeAt(i + 1) == 117) {
					var h0 = hexDigit(s.charCodeAt(i + 2));
					var h1 = hexDigit(s.charCodeAt(i + 3));
					var h2 = hexDigit(s.charCodeAt(i + 4));
					var h3 = hexDigit(s.charCodeAt(i + 5));
					if (h0 >= 0 && h1 >= 0 && h2 >= 0 && h3 >= 0) {
						out.addChar((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
						i += 6;
						continue;
					}
				} else if (i + 3 <= len) {
					var h0 = hexDigit(s.charCodeAt(i + 1));
					var h1 = hexDigit(s.charCodeAt(i + 2));
					if (h0 >= 0 && h1 >= 0) {
						out.addChar((h0 << 4) | h1);
						i += 3;
						continue;
					}
				}
			}
			out.addChar(c);
			i++;
		}
		return out.toString();
	}

	// (exact: each number a whole one of 2^-1074s, the least a double has, their sum rounded once)
	static function sumPrecise(items:Dynamic):Float {
		if (items == null || same(items, undef())) return error("TypeError", Seed.text(items) + " is not iterable");
		var sum = BigInts.ofNumber(0), beyond = 0.0, zero = -0.0;
		Steps.of(items).each(v -> {
			if (!isNumber(v)) error("TypeError", "Math.sumPrecise: " + describe(v) + " is not a number");
			var x:Float = v, size = Math.abs(x);
			if (!Math.isFinite(x)) beyond += x;
			else if (x == 0) zero += x;
			else {
				zero = 0.0;
				var by = size >= 9007199254740992.0 ? 0 : size < 1e-15 ? 1074 : 102;
				sum = BigInts.add(sum, BigInts.shift(BigInts.ofNumber(x * Math.pow(2, by == 1074 ? 537 : by) * (by == 1074 ? Math.pow(2, 537) : 1)), BigInts.ofNumber(1074 - by), true));
			}
		});
		return beyond != 0 ? beyond : sum.mag.length == 0 ? zero : BigInts.toFloat(sum, 1074);
	}

	// Globals: functions, Math, console, Reflect, globalThis and the Test262 harness.
	static function setupGlobals():Void {
		globals.set("undefined", undef());
		globals.set("NaN", Math.NaN);
		globals.set("Infinity", Math.POSITIVE_INFINITY);
		var number:JsObject = globals.get("Number");
		Named.only("parseInt", {
			fixed(number, "parseInt", 2, (_, a0:Dynamic, a1:Dynamic, _) -> Numbers.parseInteger(Seed.text(a0), a1));
			globals.set("parseInt", number.getOwn("parseInt"));
		});
		Named.only("parseFloat", {
			fixed(number, "parseFloat", 1, (_, a0:Dynamic, _, _) -> Numbers.parseDecimalPrefix(Seed.text(a0)));
			globals.set("parseFloat", number.getOwn("parseFloat"));
		});
		globals.set("isNaN", native("isNaN", 1, (_, a, _) -> Math.isNaN(Seed.numeric(arg(a, 0)))));
		globals.set("isFinite", native("isFinite", 1, (_, a, _) -> Math.isFinite(Seed.numeric(arg(a, 0)))));
		var math = new JsObject(ObjectProto);
		globals.set("Math", math);
		math.setOwn(Symbols.toStringTag, "Math", Attr.HIDDEN | Attr.READONLY);
		constant(math, "PI", Math.PI);
		constant(math, "E", Math.exp(1));
		constant(math, "LN2", Math.log(2));
		constant(math, "LN10", Math.log(10));
		constant(math, "LOG2E", 1 / Math.log(2));
		constant(math, "LOG10E", 1 / Math.log(10));
		constant(math, "SQRT2", Math.sqrt(2));
		constant(math, "SQRT1_2", Math.sqrt(0.5));
		Named.only(["abs", "floor", "ceil", "trunc", "round", "sqrt", "cbrt", "sin", "cos", "tan", "asin", "acos", "atan", "exp", "expm1", "log", "log1p", "log2", "log10", "sign", "fround", "f16round", "clz32", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh"], for (name in ["abs", "floor", "ceil", "trunc", "round", "sqrt", "cbrt", "sin", "cos", "tan", "asin", "acos", "atan", "exp", "expm1", "log", "log1p", "log2", "log10", "sign", "fround", "f16round", "clz32", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh"])
			fixed(math, name, 1, (_, a0:Dynamic, _, _) -> Numbers.math(name, Seed.numeric(a0), 0)));
		Named.only(["pow", "atan2", "imul"], for (name in ["pow", "atan2", "imul"]) fixed(math, name, 2, (_, a0:Dynamic, a1:Dynamic, _) -> name == "imul" ? toInt32(a0) * toInt32(a1) : Numbers.math(name, Seed.numeric(a0), Seed.numeric(a1))));
		Named.only("sumPrecise", fixed(math, "sumPrecise", 1, (_, a0:Dynamic, _, _) -> sumPrecise(a0)));
		Named.only("random", fixed(math, "random", 0, (_, _, _, _) -> Math.random()));
		Named.only(["min", "max", "hypot"], for (name in ["min", "max", "hypot"]) method(math, name, 2, (_, a, _) -> {
			if (name == "hypot") {
				var values = [for (v in a) Seed.numeric(v)];
				var sum = 0.0;
				var inf = false;
				var nan = false;
				for (n in values) {
					if (!Math.isFinite(n) && !Math.isNaN(n)) inf = true;
					if (Math.isNaN(n)) nan = true;
					sum += n * n;
				}
				return inf ? Math.POSITIVE_INFINITY : nan ? Math.NaN : Math.sqrt(sum);
			}
			// (every argument converted, in order, before a NaN decides the result)
			var min = name == "min", result = min ? Math.POSITIVE_INFINITY : Math.NEGATIVE_INFINITY, nan = false;
			for (v in a) {
				var n = Seed.numeric(v);
				if (Math.isNaN(n)) nan = true;
				else if (min ? (n < result || n == 0 && result == 0 && 1 / n < 0) : (n > result || n == 0 && result == 0 && 1 / n > 0)) result = n;
			}
			if (nan) return Math.NaN;
			return result;
		}));
		// (frozen: compiled code calls Math's functions itself, so replacing
		// one is a TypeError rather than a change the code would not see)
		if (freezeBuiltins) math.extensible = false;
		var console = new JsObject(ObjectProto);
		console.setOwn(Symbols.toStringTag, "console", Attr.HIDDEN | Attr.READONLY);
		globals.set("console", console);
		var counts = new Map<String, Int>();
		var timers = new Map<String, Float>();
		var groupDepth = 0;
		inline function consoleOp(name:String, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic):Void
			console.setOwn(name, native(name, 0, fn), 0);
		inline function labelOf(a:Array<Dynamic>):String
			return a.length == 0 || same(a[0], undef()) ? "default" : Seed.text(a[0]);
		function writeConsole(text:String, toStderr:Bool):Void {
			var out = text;
			if (groupDepth > 0) {
				var pad = StringTools.lpad("", " ", groupDepth * 2);
				out = pad + StringTools.replace(text, "\n", "\n" + pad);
			}
			if (toStderr) Sys.stderr().writeString(out + "\n") else Sys.print(out + "\n");
		}
		function formatDuration(ms:Float):String {
			var rounded = Math.round(ms * 1000.0) / 1000.0;
			return Seed.numberText(rounded) + " ms";
		}
		Named.only(["log", "info", "debug", "error", "warn"], for (name in ["log", "info", "debug", "error", "warn"]) consoleOp(name, (_, a, _) -> {
			if (Inspect.console != null) Inspect.console(name == "warn" ? "warning" : name, a);
			writeConsole(Inspect.format(a), name == "error" || name == "warn");
			return undef();
		}));
		Named.only("trace", consoleOp("trace", (_, a, _) -> {
			if (Inspect.console != null) Inspect.console("trace", a);
			var body = a.length > 0 ? "Trace: " + Inspect.format(a) : "Trace";
			writeConsole(body, true);
			return undef();
		}));
		Named.only("assert", consoleOp("assert", (_, a, _) -> {
			if (a.length > 0 && Seed.truth(a[0])) return undef();
			var data:Array<Dynamic> = a.length > 1 ? a.slice(1) : [];
			var message = "Assertion failed";
			if (data.length == 0) {
				data.push(message);
			} else if (!Std.isOfType(data[0], String)) {
				data.unshift(message);
			} else {
				data[0] = message + ": " + (data[0] : String);
			}
			if (Inspect.console != null) Inspect.console("assert", data);
			writeConsole(Inspect.format(data), true);
			return undef();
		}));
		Named.only("clear", consoleOp("clear", (_, _, _) -> {
			groupDepth = 0;
			if (Inspect.console != null) Inspect.console("clear", []);
			return undef();
		}));
		Named.only("dir", consoleOp("dir", (_, a, _) -> {
			if (Inspect.console != null) Inspect.console("dir", a);
			var item = a.length > 0 ? a[0] : undef();
			writeConsole(try Inspect.inspect(item, 2, false) catch (_:Dynamic) "[Object]", false);
			return undef();
		}));
		Named.only("dirxml", consoleOp("dirxml", (_, a, _) -> {
			if (Inspect.console != null) Inspect.console("dirxml", a);
			writeConsole(Inspect.format(a), false);
			return undef();
		}));
		Named.only("table", consoleOp("table", (_, a, _) -> {
			if (Inspect.console != null) Inspect.console("table", a);
			writeConsole(Inspect.formatTable(arg(a, 0), arg(a, 1)), false);
			return undef();
		}));
		Named.only("count", consoleOp("count", (_, a, _) -> {
			var label = labelOf(a);
			var n = (counts.exists(label) ? counts.get(label) : 0) + 1;
			counts.set(label, n);
			var msg = label + ": " + n;
			if (Inspect.console != null) Inspect.console("count", [msg]);
			writeConsole(msg, false);
			return undef();
		}));
		Named.only("countReset", consoleOp("countReset", (_, a, _) -> {
			var label = labelOf(a);
			if (counts.exists(label)) {
				counts.remove(label);
			} else {
				var msg = 'Count for \'$label\' does not exist';
				if (Inspect.console != null) Inspect.console("warning", [msg]);
				writeConsole(msg, true);
			}
			return undef();
		}));
		Named.only("group", consoleOp("group", (_, a, _) -> {
			if (Inspect.console != null) Inspect.console("startGroup", a);
			if (a.length > 0) writeConsole(Inspect.format(a), false);
			groupDepth++;
			return undef();
		}));
		Named.only("groupCollapsed", consoleOp("groupCollapsed", (_, a, _) -> {
			if (Inspect.console != null) Inspect.console("startGroupCollapsed", a);
			if (a.length > 0) writeConsole(Inspect.format(a), false);
			groupDepth++;
			return undef();
		}));
		Named.only("groupEnd", consoleOp("groupEnd", (_, _, _) -> {
			if (groupDepth > 0) groupDepth--;
			if (Inspect.console != null) Inspect.console("endGroup", []);
			return undef();
		}));
		Named.only("time", consoleOp("time", (_, a, _) -> {
			var label = labelOf(a);
			if (timers.exists(label)) {
				var msg = 'Timer \'$label\' already exists';
				if (Inspect.console != null) Inspect.console("warning", [msg]);
				writeConsole(msg, true);
			} else {
				timers.set(label, Sys.time() * 1000.0);
			}
			return undef();
		}));
		Named.only("timeLog", consoleOp("timeLog", (_, a, _) -> {
			var label = labelOf(a);
			if (!timers.exists(label)) {
				var msg = 'Timer \'$label\' does not exist';
				if (Inspect.console != null) Inspect.console("warning", [msg]);
				writeConsole(msg, true);
			} else {
				var elapsed = Sys.time() * 1000.0 - timers.get(label);
				var args:Array<Dynamic> = [label + ": " + formatDuration(elapsed)];
				for (i in 1...a.length) args.push(a[i]);
				if (Inspect.console != null) Inspect.console("log", args);
				writeConsole(Inspect.format(args), false);
			}
			return undef();
		}));
		Named.only("timeEnd", consoleOp("timeEnd", (_, a, _) -> {
			var label = labelOf(a);
			if (!timers.exists(label)) {
				var msg = 'Timer \'$label\' does not exist';
				if (Inspect.console != null) Inspect.console("warning", [msg]);
				writeConsole(msg, true);
			} else {
				var elapsed = Sys.time() * 1000.0 - timers.get(label);
				timers.remove(label);
				var msg = label + ": " + formatDuration(elapsed);
				if (Inspect.console != null) Inspect.console("timeEnd", [msg]);
				writeConsole(msg, false);
			}
			return undef();
		}));
		// Test262 harness (assert.js, sta.js, compareArray.js)
		var assert = native("assert", 2, (_, a, _) -> {
			if (arg(a, 0) != true) error("Test262Error", arg(a, 1) == undef() ? "Expected true but got " + Seed.text(arg(a, 0)) : Seed.text(arg(a, 1)));
			return undef();});
		globals.set("assert", assert);
		Named.only("sameValue", fixed(assert, "sameValue", 2, (_, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			if (!sameValue(a0, a1)) error("Test262Error", (a2 == undef() ? "" : Seed.text(a2) + " ") + "Expected SameValue(" + Inspect.format([a0]) + ", " + Inspect.format([a1]) + ") to be true");
			return undef();}));
		Named.only("notSameValue", fixed(assert, "notSameValue", 2, (_, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			if (sameValue(a0, a1)) error("Test262Error", (a2 == undef() ? "" : Seed.text(a2) + " ") + "Expected SameValue to be false");
			return undef();}));
		Named.only("throws", fixed(assert, "throws", 2, (_, a0:Dynamic, a1:Dynamic, _) -> {
			var expected = a0;
			var f = callback(a1);
			var caught = false;
			try call(f, undef(), []) catch (e:Dynamic) {
				caught = true;
				if (!isObject(e) || get(e, "constructor") != expected) error("Test262Error", "Expected a " + Seed.text(get(expected, "name")) + " to be thrown but got " + (isObject(e) ? Seed.text(get(get(e, "constructor"), "name")) : Seed.text(e)));
			}
			if (!caught) error("Test262Error", "Expected a " + Seed.text(get(expected, "name")) + " to be thrown but no exception was thrown at all");
			return undef();
		}));
		Named.only("compareArray", fixed(assert, "compareArray", 2, (_, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			var x = a0, y = a1;
			var same = lengthOf(x) == lengthOf(y);
			var i:Float = 0;
			while (same && i < lengthOf(x)) {
				if (!sameValue(get(x, i), get(y, i))) same = false;
				i++;
			}
			if (!same) error("Test262Error", "Actual " + Inspect.format([x]) + " and expected " + Inspect.format([y]) + " should have the same contents. " + (a2 == undef() ? "" : Seed.text(a2)));
			return undef();
		}));
		globals.set("$EXPECT_ASYNC", native("$EXPECT_ASYNC", 0, (_, _, _) -> {
			asyncExpected = true;
			asyncDone = 0;
			return undef();}));
		globals.set("$DONE", native("$DONE", 1, (_, a, _) -> {
			if (arg(a, 0) != undef()) throw arg(a, 0);
			if (++asyncDone != 1) error("Test262Error", "$DONE called more than once");
			return undef();}));
		globals.set("$ERROR", native("$ERROR", 1, (_, a, _) -> error("Test262Error", Seed.text(arg(a, 0)))));
		globals.set("$DONOTEVALUATE", native("$DONOTEVALUATE", 0, (_, _, _) -> error("Test262Error", "Test262: This statement should not be evaluated.")));
		var harness = new JsObject(ObjectProto);
		Named.only("detachArrayBuffer", fixed(harness, "detachArrayBuffer", 1, (_, a0:Dynamic, _, _) -> Buffers.detach(a0)));
		globals.set("$262", harness);
		var globalObject = new JsObject(ObjectProto);
		globals.set("globalThis", globalObject);
		for (name => v in globals) if (name != "globalThis") globalObject.setOwn(name, v, Attr.HIDDEN);
	}

	// Reflect (Builtins.installReflect: a program that names it)
	public static function setupReflect():Void {
		var reflect = new JsObject(ObjectProto);
		globals.set("Reflect", reflect);
		reflect.setOwn(Symbols.toStringTag, "Reflect", Attr.HIDDEN | Attr.READONLY);
		// (each takes an object, else a TypeError, and reports a refusal as false)
		function target(a:Array<Dynamic>, name:String):JsObject {
			var o = arg(a, 0);
			if (!isObject(o)) error("TypeError", "Reflect." + name + " called on non-object");
			return o;
		}
		method(reflect, "ownKeys", 1, (_, a, _) -> array([for (k in ownPropertyKeys(target(a, "ownKeys"))) Symbols.isSymbolKey(k) && Symbols.fromKey(k) != null ? (Symbols.fromKey(k) : Dynamic) : k]));
		method(reflect, "has", 2, (_, a, _) -> has(target(a, "has"), arg(a, 1)));
		method(reflect, "get", 2, (_, a, _) -> {
			var o = target(a, "get");
			return getKey(o, key(arg(a, 1)), a.length > 2 ? a[2] : o);});
		method(reflect, "set", 3, (_, a, _) -> {
			var o = target(a, "set");
			return setResult(o, key(arg(a, 1)), arg(a, 2), a.length > 3 ? a[3] : o);});
		fixed(reflect, "apply", 3, (_, a0:Dynamic, a1:Dynamic, a2:Dynamic) -> {
			if (!isCallable(a0)) error("TypeError", "Function.prototype.apply was called on " + Seed.text(Inspect.inspect(a0)) + ", which is " + Seed.typeOf(a0) + " and not a function");
			if (!isObject(a2)) error("TypeError", "CreateListFromArrayLike called on non-object");
			return call(a0, a1, arrayLikeList(a2));});
		method(reflect, "construct", 2, (_, a, _) -> {
			var nt = a.length > 2 ? a[2] : arg(a, 0);
			if (!isConstructor(arg(a, 0))) error("TypeError", describe(arg(a, 0)) + " is not a constructor");
			if (!isConstructor(nt)) error("TypeError", describe(nt) + " is not a constructor");
			if (!isObject(arg(a, 1))) error("TypeError", "CreateListFromArrayLike called on non-object");
			return construct(arg(a, 0), arrayLikeList(arg(a, 1)), nt);});
		method(reflect, "getPrototypeOf", 1, (_, a, _) -> prototypeOf(target(a, "getPrototypeOf")));
		method(reflect, "setPrototypeOf", 2, (_, a, _) -> {
			var o = target(a, "setPrototypeOf"), p = arg(a, 1);
			if (p != null && !isObject(p)) error("TypeError", "Object prototype may only be an Object or null: " + Seed.text(p));
			return setPrototypeResult(o, p);});
		method(reflect, "defineProperty", 3, (_, a, _) -> Objects.defineResult(target(a, "defineProperty"), key(arg(a, 1)), arg(a, 2)));
		method(reflect, "deleteProperty", 2, (_, a, _) -> removeResult(target(a, "deleteProperty"), key(arg(a, 1))));
		method(reflect, "getOwnPropertyDescriptor", 2, (_, a, _) -> descriptor(target(a, "getOwnPropertyDescriptor"), key(arg(a, 1))));
		method(reflect, "isExtensible", 1, (_, a, _) -> Exotics.isExtensible(target(a, "isExtensible")));
		method(reflect, "preventExtensions", 1, (_, a, _) -> Exotics.preventExtensions(target(a, "preventExtensions")));
	}
}
