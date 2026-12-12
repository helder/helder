package helder.js;

import helder.js.Values;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.Symbols.JsSymbol;
import helder.js.Lib.*;

private typedef Read = {value:Dynamic, source:Null<String>, items:Array<Read>, fields:Map<String, Read>};

// JSON.parse (key order kept, revivers) and JSON.stringify (replacers, indentation, toJSON).
class Json {
	// (a site of the runtime's own: toJSON is absent from most objects' shapes)
	public static final toJSONSite = new Site("toJSON");
	// (the powers of ten a decimal of at most 15 digits divides by exactly)
	static final tens = [for (k in 0...16) Math.pow(10, k)];
	// (the shapes recent objects ended with: a parse's next object of the same keys reads its keys against one)
	static inline var RECENT = 8;

	public static function setup():Void {
		var json = new JsObject(Builtins.ObjectProto);
		json.setOwn(Symbols.toStringTag, "JSON", Attr.HIDDEN | Attr.READONLY);
		json.setOwn("parse", Builtins.nativeFunction("parse", 2, (_, a, _) -> {
			var json = new Json(Seed.text(arg(a, 0))), reviver = arg(a, 1);
			if (!isCallable(reviver)) return json.document();
			json.reads = [];
			var value = json.document();
			return revive(object([""], [value]), "", reviver, json.reads[0]);
		}), Attr.HIDDEN);
		json.setOwn("stringify", Builtins.nativeFunction("stringify", 3, (_, a, _) -> stringify(arg(a, 0), arg(a, 1), arg(a, 2))), Attr.HIDDEN);
		RawJson.setup(json);
		Builtins.globals.set("JSON", json);
	}

	// InternalizeJSONProperty: a primitive still as it was read gives the reviver its source
	static function revive(holder:Dynamic, k:String, reviver:Dynamic, read:Null<Read>):Dynamic {
		var v = getKey(holder, k, holder), context = new JsObject(Builtins.ObjectProto);
		if (read != null && !(isObject(v) ? same(v, read.value) : sameValue(v, read.value))) read = null;
		if (isObject(v)) {
			var list = Exotics.isArray(v), names = list ? [for (i in 0...Std.int(Arrays.lengthOf(v))) Std.string(i)] : keys(v);
			for (i in 0...names.length) {
				var r = revive(v, names[i], reviver, read == null ? null : list ? read.items[i] : read.fields.get(names[i]));
				if (same(r, undef())) removeResult(v, names[i]);
				else Objects.defineResult(v, names[i], object(["value", "writable", "enumerable", "configurable"], [r, true, true, true]));
			}
		} else if (read != null) context.setOwn("source", read.source);
		return call(reviver, holder, [k, v, context]);
	}

	// (an object's, by key: the last of a key read twice)
	var fieldsRead:Null<Map<String, Read>> = null;
	// (what was read, for a reviver: each value with its source; null when there is none)
	var reads:Null<Array<Read>> = null;

	var s:String;
	var i = 0;
	final recent:Array<Shape> = [];
	// (the values read of the objects not yet ended)
	final open:Array<Dynamic> = [];

	function new(s:String) this.s = s;

	inline function code(k:Int):Int return k < s.length ? StringTools.fastCodeAt(s, k) : -1;

	function fail():Dynamic {
		return error("SyntaxError", i >= s.length ? "Unexpected end of JSON input" : "Unexpected token '" + s.charAt(i) + "', \"" + (s.length > 30 ? s.substr(0, 30) + "\"... " : s + "\" ") + "is not valid JSON");
	}

	inline function space() if (i < s.length && StringTools.fastCodeAt(s, i) <= 32) spaces();

	function spaces() while (i < s.length) {
		var c = StringTools.fastCodeAt(s, i);
		if (c == 32 || c == 9 || c == 10 || c == 13) i++; else break;
	}

	function document():Dynamic {
		space();
		var v = value();
		space();
		if (i < s.length) fail();
		return v;
	}

	function value():Dynamic {
		if (reads == null) return bare();
		var start = i, outer = reads;
		reads = [];
		fieldsRead = null;
		var v = bare(), inner = reads;
		outer.push({value: v, source: isObject(v) ? null : s.substring(start, i), items: inner, fields: fieldsRead ?? []});
		reads = outer;
		return v;
	}

	function bare():Dynamic {
		if (i >= s.length) return fail();
		return switch StringTools.fastCodeAt(s, i) {
			case "{".code: parseObject();
			case "[".code: parseArray();
			case "\"".code: string();
			case "t".code if (s.substr(i, 4) == "true"):
				i += 4;
				true;
			case "f".code if (s.substr(i, 5) == "false"):
				i += 5;
				false;
			case "n".code if (s.substr(i, 4) == "null"):
				i += 4;
				null;
			case "-".code | "0".code | "1".code | "2".code | "3".code | "4".code | "5".code | "6".code | "7".code | "8".code | "9".code: number();
			case _: fail();
		}
	}

	// (an object's keys read against a recent shape's while they are its: no
	// string made for them, and the object given that shape at once)
	function parseObject():Dynamic {
		i++;
		space();
		if (code(i) == "}".code) {
			i++;
			return new JsObject(Builtins.ObjectProto);
		}
		// (keys: null while they are guess's)
		var keys:Array<String> = null, base = open.length, n = 0;
		var guess:Shape = null;
		while (true) {
			space();
			if (code(i) != "\"".code) fail();
			if (n == 0) for (r in recent) if (read(r.keys[0])) {
				guess = r;
				break;
			}
			if (keys != null) keys.push(string());
			else if (guess == null || n > 0 && !(n < guess.size() && read(guess.keys[n]))) {
				keys = guess == null ? [] : guess.keys.slice(0, n);
				keys.push(string());
			}
			n++;
			space();
			if (code(i) != ":".code) fail();
			i++;
			space();
			open.push(value());
			space();
			var d = code(i++);
			if (d == "}".code) break;
			if (d != ",".code) {
				i--;
				fail();
			}
		}
		if (keys == null && (n < guess.size() || reads != null)) keys = guess.keys.slice(0, n);
		var o = new JsObject(Builtins.ObjectProto);
		if (reads != null) fieldsRead = [for (j in 0...n) keys[j] => reads[j]];
		var shape = keys == null ? guess : shapeOf(keys);
		if (shape == null) for (j in 0...n) defineOwn(o, keys[j], open[base + j]);
		else {
			o.shape = shape;
			o.s0 = open[base];
			if (n > 1) o.s1 = open[base + 1];
			if (n > 2) o.s2 = open[base + 2];
			if (n > 3) o.s3 = open[base + 3];
			if (n > JsObject.INLINE) o.slots = JsObject.slotsOf(open, base + JsObject.INLINE);
			if (shape != guess) {
				if (recent.length >= RECENT) recent.pop();
				recent.unshift(shape);
			}
		}
		open.resize(base);
		return o;
	}

	// (a key at i, the string k exactly, without an escape: i past it)
	function read(k:String):Bool {
		var s = s, n = k.length, j = i + 1;
		if (j + n >= s.length || StringTools.fastCodeAt(s, j + n) != "\"".code) return false;
		for (x in 0...n) {
			var c = StringTools.fastCodeAt(s, j + x);
			if (c != StringTools.fastCodeAt(k, x) || c == "\\".code) return false;
		}
		i = j + n + 1;
		return true;
	}

	// (an ordinary object's shape of these keys in order, else null: an
	// index, __proto__ or a key twice, which defineOwn places)
	static function shapeOf(keys:Array<String>):Null<Shape> {
		var shape = Shapes.object;
		for (k in keys) {
			if (k == "__proto__" || index(k) >= 0 || shape.slotOf(k) >= 0) return null;
			shape = shape.with(k, 0, Shapes.KEYS, true);
			if (shape == null) return null;
		}
		return shape;
	}

	// (numbers while every element is one: a number array's nums)
	function parseArray():Dynamic {
		i++;
		space();
		if (code(i) == "]".code) {
			i++;
			return array([]);
		}
		var nums:Array<Float> = [], items:Array<Dynamic> = null;
		while (true) {
			space();
			// (Dynamic said: inferred, v is typed by nums.push's use, a Float)
			var v:Dynamic = value();
			if (items == null && isNumber(v)) nums.push(v);
			else {
				if (items == null) items = [for (x in nums) (x : Dynamic)];
				items.push(v);
			}
			space();
			var d = code(i++);
			if (d == "]".code) break;
			if (d != ",".code) {
				i--;
				fail();
			}
		}
		return items == null ? Seed.libNumberArray(nums) : array(items);
	}

	// (a decimal of at most 15 digits without an exponent: its digits as an
	// integer, divided by a power of ten, both exact, so rounded once)
	function number():Float {
		var start = i;
		var negative = code(i) == "-".code;
		if (negative) i++;
		var m = 0.0, count = 0, fraction = 0;
		if (code(i) == "0".code) {
			i++;
			count++;
		}
		else {
			while (i < s.length && code(i) >= 48 && code(i) <= 57) {
				m = m * 10 + (StringTools.fastCodeAt(s, i++) - 48);
				count++;
			}
			if (count == 0) return fail();
		}
		if (code(i) == ".".code) {
			i++;
			while (i < s.length && code(i) >= 48 && code(i) <= 57) {
				m = m * 10 + (StringTools.fastCodeAt(s, i++) - 48);
				fraction++;
			}
			if (fraction == 0) return fail();
			count += fraction;
		}
		var exponent = code(i) == "e".code || code(i) == "E".code;
		if (exponent) {
			i++;
			if (code(i) == "+".code || code(i) == "-".code) i++;
			if (digits() == 0) return fail();
		}
		if (exponent || count > 15) return Std.parseFloat(s.substring(start, i));
		var v = fraction == 0 ? m : m / tens[fraction];
		return negative ? -v : v;
	}

	function digits():Int {
		var n = 0;
		while (i < s.length && code(i) >= 48 && code(i) <= 57) {
			i++;
			n++;
		}
		return n;
	}

	// (the text between the quotes as it is, without an escape; else in runs between them)
	function string():String {
		var s = s, start = i + 1, j = start, n = s.length;
		while (j < n) {
			var c = StringTools.fastCodeAt(s, j);
			if (c == "\"".code) {
				i = j + 1;
				return s.substring(start, j);
			}
			if (c == "\\".code || c < 32) break;
			j++;
		}
		i = j;
		var b = new StringBuf();
		b.addSub(s, start, i - start);
		while (true) {
			if (i >= s.length) fail();
			var run = i;
			while (i < s.length) {
				var c = StringTools.fastCodeAt(s, i);
				if (c == "\"".code || c == "\\".code || c < 32) break;
				i++;
			}
			if (i > run) b.addSub(s, run, i - run);
			if (i >= s.length) fail();
			var c = StringTools.fastCodeAt(s, i++);
			if (c == "\"".code) return b.toString();
			if (c < 32) {
				i--;
				fail();
			}
			var e = code(i++);
			switch (e) {
				case "\"".code: b.addChar(34);
				case "\\".code: b.addChar(92);
				case "/".code: b.addChar(47);
				case "b".code: b.addChar(8);
				case "f".code: b.addChar(12);
				case "n".code: b.addChar(10);
				case "r".code: b.addChar(13);
				case "t".code: b.addChar(9);
				case "u".code:
					var value = 0;
					for (j in 0...4) {
						var c = code(i + j);
						var d = c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;
						if (d < 0) {
							i--;
							fail();
						}
						value = value * 16 + d;
					}
					b.addChar(value);
					i += 4;
				case _:
					i--;
					fail();
			}
		}
	}

	public static function quote(s:String):String {
		var b = new StringBuf();
		quoted(b, s);
		return b.toString();
	}

	// (hxmc's quoting is JSON.stringify's but for a lone surrogate, which it leaves as it is)
	public static function quoted(b:StringBuf, s:String):Void {
		var surrogate = false;
		#if (target.name == "hxmc")
		if (!hxmc.rt.StrView.isOne(s))
		#end
		for (j in 0...s.length) {
			var c = StringTools.fastCodeAt(s, j);
			if (c >= 0xd800 && c <= 0xdfff) {
				surrogate = true;
				break;
			}
		}
		if (!surrogate) {
			b.addJsonString(s);
			return;
		}
		b.addChar("\"".code);
		for (j in 0...s.length) {
			var c = StringTools.fastCodeAt(s, j);
			switch (c) {
				case 34: b.add("\\\"");
				case 92: b.add("\\\\");
				case 8: b.add("\\b");
				case 12: b.add("\\f");
				case 10: b.add("\\n");
				case 13: b.add("\\r");
				case 9: b.add("\\t");
				case _:
					var lone = c >= 0xd800 && c <= 0xdfff && !(c <= 0xdbff && j + 1 < s.length && s.charCodeAt(j + 1) >= 0xdc00 && s.charCodeAt(j + 1) <= 0xdfff) && !(c >= 0xdc00 && j > 0 && s.charCodeAt(j - 1) >= 0xd800 && s.charCodeAt(j - 1) <= 0xdbff);
					if (c < 32 || lone) b.add("\\u" + StringTools.hex(c, 4).toLowerCase()); else b.addChar(c);
			}
		}
		b.addChar("\"".code);
	}

	static function wraps(v:Dynamic, type:Dynamic):Bool
		return isObject(v) && (v : JsObject).hasOwn(Objects.PRIMITIVE) && Std.isOfType((v : JsObject).getOwn(Objects.PRIMITIVE), type);

	// (a wrapper as SerializeJSONProperty takes it: a number's and a string's converted, by their own methods)
	public static function unwrap(v:Dynamic):Dynamic
		return wraps(v, Float) ? (Seed.numeric(v) : Dynamic) : wraps(v, String) ? Seed.text(v) : isObject(v) && (v : JsObject).hasOwn(Objects.PRIMITIVE) && !wraps(v, Symbols.JsSymbol) ? (v : JsObject).getOwn(Objects.PRIMITIVE) : v;

	static function stringify(value:Dynamic, replacer:Dynamic, spaceArg:Dynamic):Dynamic {
		var replacerFn = isCallable(replacer) ? replacer : null;
		var allowed:Array<String> = null;
		if (replacerFn == null && Exotics.isArray(replacer)) {
			allowed = [];
			for (i in 0...Std.int(Arrays.lengthOf(replacer))) {
				var v:Dynamic = get(replacer, i);
				var item:Dynamic = null;
				if (Std.isOfType(v, String)) item = v; else if (isNumber(v)) item = Seed.numberText(v); else if (wraps(v, Float) || wraps(v, String)) item = Seed.text(v);
				if (item != null && allowed.indexOf(item) < 0) allowed.push(item);
			}
		}
		spaceArg = unwrap(spaceArg);
		var gap = "";
		if (isNumber(spaceArg)) {
			var n = Std.int(Math.min(10, Math.max(0, toIntegerOrInfinity(spaceArg))));
			gap = StringTools.lpad("", " ", n);
		}
		else if (Std.isOfType(spaceArg, String)) gap = (spaceArg : String).substr(0, 10);
		var w = new JsonWriter(gap, replacerFn, allowed);
		var holder:Dynamic = replacerFn == null ? null : object([""], [value]);
		return w.write(w.prepare(holder, "", 0, value), "") ? w.b.toString() : undef();
	}
}

// JSON.stringify's text in one builder: elements and properties read
// directly where an array or an object is plain (elements, fields),
// each value as SerializeJSONProperty takes it.
class JsonWriter {
	public final b = new StringBuf();
	final gap:String;
	final replacer:Dynamic;
	final allowed:Null<Array<String>>;
	final stack:Array<Dynamic> = [];

	public function new(gap:String, replacer:Dynamic, allowed:Null<Array<String>>) {
		this.gap = gap;
		this.replacer = replacer;
		this.allowed = allowed;
	}

	// the value for key of holder (an element's: null, its index), as
	// toJSON, the replacer and a wrapper's primitive make it; an index's text
	// made only for them
	// (toJSON an object's alone, as SerializeJSONProperty has it: a string's or a number's is not called)
	public function prepare(holder:Dynamic, key:Null<String>, index:Float, v:Dynamic):Dynamic {
		var object = isObject(v);
		if (object || Seed.isBigInt(v)) {
			var toJSON = object ? Sites.get(v, Json.toJSONSite) : getNamed(v, "toJSON");
			if (isCallable(toJSON)) v = call(toJSON, v, [key != null ? key : Seed.numberText(index)]);
		}
		if (replacer != null) v = call(replacer, holder, [key != null ? key : Seed.numberText(index), v]);
		else if (!object) return v;
		return isObject(v) && !(v : JsObject).shape.plain ? Json.unwrap(v) : v;
	}

	// (what write writes: not undefined, a function or a symbol)
	static function writable(v:Dynamic):Bool
		return Std.isOfType(v, String) || isNumber(v) || v == null || Std.isOfType(v, Bool) || isObject(v) && !isCallable(v) || Seed.isBigInt(v);

	// v's text written, else false and nothing written
	public function write(v:Dynamic, indent:String):Bool {
		if (Std.isOfType(v, String)) Json.quoted(b, v);
		else if (isNumber(v)) {
			var n:Float = v, k = Std.int(n);
			if (k == n && k > -2147483648) digits(k);
			else if (!(n > -2000000 && n < 2000000 && decimals(n))) b.add(Math.isFinite(n) ? Seed.numberText(n) : "null");
		}
		else if (v == null) b.add("null");
		else if (Std.isOfType(v, Bool)) b.add(v ? "true" : "false");
		else if (Std.isOfType(v, RawJson.JsRawJson)) b.add((v : RawJson.JsRawJson).raw);
		else if (Seed.isBigInt(v)) error("TypeError", "Do not know how to serialize a BigInt");
		else if (!isObject(v) || isCallable(v)) return false;
		else {
			for (o in stack) if (same(o, v)) error("TypeError", "Converting circular structure to JSON");
			stack.push(v);
			var inner = gap == "" ? "" : indent + gap;
			if (Exotics.isArray(v)) elements(v, indent, inner); else fields(v, indent, inner);
			stack.pop();
		}
		return true;
	}

	// (a number of at most 3 decimals, below 2e6, written as its digits: the integer m nearest n * 10^d that
	// m / 10^d gives back, at the fewest d, is the shortest text that does, the only one at d, n's ulp below 10^-3)
	function decimals(n:Float):Bool {
		var p = 1;
		for (d in 1...4) {
			p *= 10;
			var k = Math.round(n * p);
			if (k / p != n) continue;
			if (k < 0) {
				b.addChar("-".code);
				k = -k;
			}
			var whole = Std.int(k / p);
			digits(whole);
			b.addChar(".".code);
			k -= whole * p;
			while (d-- > 0) {
				p = Std.int(p / 10);
				var q = Std.int(k / p);
				b.addChar(48 + q);
				k -= q * p;
			}
			return true;
		}
		return false;
	}

	// (an integer's text written as it is made, not made first)
	function digits(k:Int):Void {
		if (k < 0) {
			b.addChar("-".code);
			k = -k;
		}
		var d = 1;
		while (d <= 100000000 && d * 10 <= k) d *= 10;
		while (d > 0) {
			var q = Std.int(k / d);
			b.addChar(48 + q);
			k -= q * d;
			d = Std.int(d / 10);
		}
	}

	inline function line(indent:String):Void if (gap != "") {
		b.addChar(10);
		b.add(indent);
	}

	function elements(v:Dynamic, indent:String, inner:String):Void {
		var n = Arrays.lengthOf(v);
		if (n == 0) {
			b.add("[]");
			return;
		}
		// (a plain array's elements as they are; a hole, or one past them, by get)
		var a:JsArray = Std.isOfType(v, JsArray) && (v : JsArray).shape == Shapes.array ? v : null;
		b.addChar("[".code);
		var j:Float = 0;
		while (j < n) {
			if (j > 0) b.addChar(",".code);
			line(inner);
			var k = Std.int(j);
			var e:Dynamic = a == null ? hole : a.nums != null ? (k < a.nums.length ? a.nums[k] : hole) : k < a.items.length ? a.items[k] : hole;
			if (same(e, hole)) e = get(v, Seed.numberText(j));
			if (!write(prepare(v, null, j, e), inner)) b.add("null");
			j++;
		}
		line(indent);
		b.addChar("]".code);
	}

	// (a property written unless it is not JSON: whether none was before the next)
	function field(o:JsObject, key:String, e:Dynamic, first:Bool, inner:String, ?quotedKey:String):Bool {
		var item = prepare(o, key, 0, e);
		if (!writable(item)) return first;
		b.addChar(first ? "{".code : ",".code);
		line(inner);
		if (quotedKey != null) b.add(quotedKey);
		else {
			Json.quoted(b, key);
			b.add(gap == "" ? ":" : ": ");
		}
		write(item, inner);
		return false;
	}

	static function quotedKeys(shape:Shape):Array<String> {
		if (shape.json != null) return shape.json;
		var q = [];
		for (j in 0...shape.size()) {
			var t = new StringBuf();
			Json.quoted(t, shape.keys[j]);
			t.addChar(":".code);
			q.push(t.toString());
		}
		return shape.json = q;
	}

	function fields(v:Dynamic, indent:String, inner:String):Void {
		var o:JsObject = v;
		var first = true;
		var shape = o.shape, layout = o.layout;
		if (allowed != null || o.bits & JsObject.PROXY != 0 || o.form != Form.PLAIN) for (k in (allowed != null ? allowed : keys(o))) first = field(o, k, get(o, k), first, inner);
		// (a plain object's properties by its shape's slots while it has that shape; its keys in their order, no index among them)
		else if (layout == null && !shape.dict && shape.plain && !shape.indexed()) {
			var q = gap == "" ? quotedKeys(shape) : null;
			for (j in 0...shape.size()) first = field(o, shape.keys[j], o.shape == shape ? o.getSlot(j) : get(o, shape.keys[j]), first, inner, q != null ? q[j] : null);
		}
		// (an object type's or typed class's fields by its layout, without own properties of its own)
		else if (layout != null && shape == layout.root && !layout.indexed()) {
			for (j in 0...layout.names.length) first = field(o, layout.names[j], o.shape == shape ? layout.get(o, j) : get(o, layout.names[j]), first, inner);
		}
		else for (k in keys(o)) first = field(o, k, get(o, k), first, inner);
		if (first) b.add("{}");
		else {
			line(indent);
			b.addChar("}".code);
		}
	}
}
