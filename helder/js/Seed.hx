package helder.js;

import helder.js.Values;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.Symbols.JsSymbol;
import helder.js.Async.JsGenerator;

// Only the semantics/runtime is Haxe. No TypeScript source passes through the Haxe typer.
class Undefined {
	// (document.all: another value of it, with a collection's properties; SlotsJit's code has it != null)
	public final like:Null<JsObject>;

	public function new(?like:JsObject) this.like = like;
}

class Seed {
	public static var undefinedValue:Dynamic = new Undefined();
	public static function getUndefined():Dynamic return undefinedValue;

	public static function consoleNumber(v:Float):String return v == 0 && 1 / v < 0 ? "-0" : numberText(v);

	public static function consoleText(v:Dynamic):String return Std.isOfType(v, String) ? v : Inspect.inspect(v);

	// (JS's ** differs from pow for a NaN exponent and for ±1 to an infinite power)
	public static function power(a:Float, b:Float):Float {
		if (Math.isNaN(b)) return Math.NaN;
		if (b == 0) return 1;
		if ((a == 1 || a == -1) && !Math.isFinite(b)) return Math.NaN;
		return Math.pow(a, b);
	}

	public static function modulo(a:Float, b:Float):Float {
		// Integral int32 operands take an exact integer remainder (the sign follows
		// the dividend, as in JS; 0*a gives -0 for negative dividends). Others use fmod.
		var d = b < 0 ? -b : b;
		if (a >= -2147483647.0 && a <= 2147483647.0 && d >= 1.0 && d <= 2147483647.0) {
			var x = Std.int(a), y = Std.int(d);
			if (x == a && y == d) {
				var r = x % y;
				return r == 0 ? 0 * a : r;
			}
		}
		return a % b;
	}

	// (integers by their digits: hxmc's shortest digits are exact big-integer
	// arithmetic, slow for the numbers most text is made of)
	public static function numberText(v:Float):String {
		if (v == 0) return "0";
		if (v >= -2147483648.0 && v <= 2147483647.0) {
			var i = Std.int(v);
			if (i == v) return Std.string(i);
		} else if (v > -9007199254740992.0 && v < 9007199254740992.0 && Math.ffloor(v) == v) {
			var a = v < 0 ? -v : v, high = Math.ffloor(a / 1e9);
			var low = Std.string(Std.int(a - high * 1e9));
			return (v < 0 ? "-" : "") + Std.string(Std.int(high)) + "000000000".substr(low.length) + low;
		}
		// (the rest: the shortest digits, powers of two too)
		return Numbers.text(v);
	}

	public static function text(v:Dynamic):String {
		if (Std.isOfType(v, String)) return v;
		if (Lib.same(v, undefinedValue)) return "undefined";
		if (v == null) return "null";
		if (Std.isOfType(v, Bool)) return v ? "true" : "false";
		if (Std.isOfType(v, Float)) return numberText(v);
		if (Std.isOfType(v, Symbols.JsSymbol)) return Lib.error("TypeError", "Cannot convert a Symbol value to a string");
		if (Lib.isObject(v)) return text(Lib.toPrimitive(v, "string"));
		return Std.string(v);
	}

	// (BigInts' part in the conversions and the operators, set when it is
	// installed: a program without BigInts links none of them. The two-valued
	// ones are called where either is a BigInt)
	public static var bigIntProto:JsObject = null;
	public static var bigIntCheck:Null<Dynamic->Bool> = null;
	public static var bigIntEq:Null<(Dynamic, Dynamic) -> Bool> = null;
	public static var bigIntLoose:(Dynamic, Dynamic) -> Bool = null;
	public static var bigIntAdd:(Dynamic, Dynamic) -> Dynamic = null;
	// (-1, 0, 1, or 2 where they have no order)
	public static var bigIntOrder:(Dynamic, Dynamic) -> Int = null;
	public static var bigIntTruth:Null<Dynamic->Bool> = null;
	public static var bigIntNumber:Dynamic->Float = null;

	public static inline function isBigInt(v:Dynamic):Bool return bigIntCheck != null && bigIntCheck(v);

	public static function truth(v:Dynamic):Bool {
		if (v == null || Lib.same(v, undefinedValue)) return false;
		if (Std.isOfType(v, Bool)) return v;
		if (Std.isOfType(v, Float)) {
			var n:Float = v;
			return n != 0 && !Math.isNaN(n);
		}
		if (Std.isOfType(v, String)) {
			var s:String = v;
			return s.length > 0;
		}
		if (isBigInt(v)) return bigIntTruth(v);
		return !Std.isOfType(v, Undefined);
	}

	// (typeof's answers, these strings and no others: compiled code tells one from another by its address)
	public static final TYPEOF = ["undefined", "object", "boolean", "number", "string", "function", "symbol", "bigint"];
	public static inline var NUMBER = 3;
	public static inline var STRING = 4;

	public static function typeOf(v:Dynamic):String {
		var t = TYPEOF;
		if (Lib.same(v, undefinedValue)) return t[0];
		if (v == null) return t[1];
		if (Kind.bool(v)) return t[2];
		if (Kind.number(v)) return t[NUMBER];
		if (Kind.string(v)) return t[STRING];
		if (Std.isOfType(v, Symbols.JsSymbol)) return t[6];
		if (Std.isOfType(v, JsFunction)) return t[5];
		if (isBigInt(v)) return t[7];
		return Std.isOfType(v, Undefined) ? t[0] : t[1];
	}

	public static function strictEq(a:Dynamic, b:Dynamic):Bool {
		// (numbers by value, NaN unequal; strings by value; the rest by identity)
		if (Kind.number(a)) return Kind.number(b) && Kind.float(a) == Kind.float(b);
		if (Lib.same(a, b)) return true;
		if (Kind.number(b) || Std.isOfType(a, JsObject)) return false;
		if (Kind.string(a)) return Kind.string(b) && (a : String) == (b : String);
		if (a == b) return true;
		return bigIntEq != null && bigIntEq(a, b);
	}

	public static function looseEq(a:Dynamic, b:Dynamic):Bool {
		var nullishA = a == null || Std.isOfType(a, Undefined), nullishB = b == null || Std.isOfType(b, Undefined);
		if (nullishA || nullishB) return nullishA && nullishB;
		if (Kind.number(a) && Kind.number(b) || Kind.string(a) && Kind.string(b)) return strictEq(a, b);
		var ta = typeOf(a), tb = typeOf(b);
		if (ta == tb || ta == "function" && tb == "object" || ta == "object" && tb == "function") return strictEq(a, b);
		if (ta == "boolean") return looseEq(numeric(a), b);
		if (tb == "boolean") return looseEq(a, numeric(b));
		if (Lib.isObject(a)) return looseEq(Lib.toPrimitive(a, "default"), b);
		if (Lib.isObject(b)) return looseEq(a, Lib.toPrimitive(b, "default"));
		if (ta == "symbol" || tb == "symbol") return false;
		if (ta == "bigint" || tb == "bigint") return bigIntLoose(a, b);
		return numeric(a) == numeric(b);
	}

	public static function numeric(v:Dynamic):Float {
		if (Kind.number(v)) return Kind.float(v);
		if (Lib.same(v, undefinedValue)) return Math.NaN;
		if (v == null) return 0;
		if (Std.isOfType(v, Bool)) return v ? 1 : 0;
		if (Std.isOfType(v, String)) return numberFromString(v);
		if (Std.isOfType(v, Symbols.JsSymbol)) return Lib.error("TypeError", "Cannot convert a Symbol value to a number");
		if (Lib.isObject(v)) return numeric(Lib.toPrimitive(v, "number"));
		if (isBigInt(v)) return Lib.error("TypeError", "Cannot convert a BigInt value to a number");
		return v;
	}

	public static function whitespace(c:Int):Bool {
		return c >= 9 && c <= 13 || c == 32 || c == 160 || c == 5760 || c >= 8192 && c <= 8202 || c == 8232 || c == 8233 || c == 8239 || c == 8287 || c == 12288 || c == 65279;
	}

	static final tens = [1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15];

	static function numberFromString(value:String):Float {
		// (plain decimals, "42" or "-3.5": no trimming, no copy; up to 15 digits an integer is exact)
		var n = value.length, i = 0, k = 0.0, dot = -1;
		if (n > 0 && value.charCodeAt(0) == 45) i++;
		var from = i;
		while (i < n) {
			var c = value.charCodeAt(i);
			if (c >= 48 && c <= 57) k = k * 10 + (c - 48);
			else if (c == 46 && dot < 0) dot = i;
			else break;
			i++;
		}
		if (i == n && i > from && (dot < 0 || i - from > 1)) {
			// (both exact below 2^53 and 10^22, one division rounds right: Clinger's fast path)
			var digits = dot < 0 ? n - from : n - from - 1;
			if (digits <= 15) {
				if (dot >= 0) k /= tens[n - dot - 1];
				return from > 0 ? -k : k;
			}
			return Std.parseFloat(value);
		}
		var start = 0;
		var end = value.length;
		while (start < end && whitespace(value.charCodeAt(start))) start++;
		while (end > start && whitespace(value.charCodeAt(end - 1))) end--;
		var s = value.substring(start, end);
		if (s == "") return 0;
		if (s == "Infinity" || s == "+Infinity") return Math.POSITIVE_INFINITY;
		if (s == "-Infinity") return Math.NEGATIVE_INFINITY;
		if (s.length >= 2 && s.charAt(0) == "0") {
			var prefix = s.charAt(1).toLowerCase();
			if (prefix == "x" || prefix == "o" || prefix == "b") {
				if (s.length == 2) return Math.NaN;
				var radix = prefix == "x" ? 16 : prefix == "o" ? 8 : 2;
				// Convert radix-prefixed input exactly to decimal before parsing.
				var limbs:Array<Int> = [0];
				for (i in 2...s.length) {
					var c = s.charCodeAt(i);
					var digit = c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;
					if (digit < 0 || digit >= radix) return Math.NaN;
					var carry = digit;
					for (j in 0...limbs.length) {
						var n = limbs[j] * radix + carry;
						limbs[j] = n % 10000000;
						carry = Std.int(n / 10000000);
					}
					if (carry > 0) limbs.push(carry);
				}
				var decimal = new StringBuf();
				decimal.add(limbs[limbs.length - 1]);
				var i = limbs.length - 1;
				while (i > 0) {
					var part = Std.string(limbs[--i]);
					while (part.length < 7) part = "0" + part;
					decimal.add(part);
				}
				return Std.parseFloat(decimal.toString());
			}
		}
		var i = 0;
		if (s.charAt(i) == "+" || s.charAt(i) == "-") i++;
		var digits = 0;
		while (i < s.length && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) {
			i++;
			digits++;
		}
		if (s.charAt(i) == ".") {
			i++;
			while (i < s.length && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) {
				i++;
				digits++;
			}
		}
		if (digits == 0) return Math.NaN;
		if (s.charAt(i) == "e" || s.charAt(i) == "E") {
			i++;
			if (s.charAt(i) == "+" || s.charAt(i) == "-") i++;
			var exponentStart = i;
			while (i < s.length && s.charCodeAt(i) >= 48 && s.charCodeAt(i) <= 57) i++;
			if (i == exponentStart) return Math.NaN;
		}
		return i == s.length ? Std.parseFloat(s) : Math.NaN;
	}

	public static function add(a:Dynamic, b:Dynamic):Dynamic {
		if (Lib.isObject(a)) a = Lib.toPrimitive(a, "default");
		if (Lib.isObject(b)) b = Lib.toPrimitive(b, "default");
		if (Std.isOfType(a, String) || Std.isOfType(b, String)) return text(a) + text(b);
		if (isBigInt(a) || isBigInt(b)) {
			// (a symbol refused as it is everywhere, before the mix)
			if (Std.isOfType(a, Symbols.JsSymbol) || Std.isOfType(b, Symbols.JsSymbol)) return numeric(Std.isOfType(a, Symbols.JsSymbol) ? a : b);
			return bigIntAdd(a, b);
		}
		return numeric(a) + numeric(b);
	}

	public static function concat(a:String, b:String):String return a + b;

	// (a template's or a chain of +'s pieces: one string, hxmc's concat3 and concat4)
	public static function concat3(a:String, b:String, c:String):String return a + b + c;

	public static function concat4(a:String, b:String, c:String, d:String):String return a + b + c + d;

	// +'s operand as text: an object by its primitive with the default hint, as add
	public static function plusText(v:Dynamic):String return text(Lib.isObject(v) ? Lib.toPrimitive(v, "default") : v);

	public static function stringEq(a:String, b:String):Bool return a == b;

	public static function stringLength(a:String):Float return a.length;

	public static function print(s:String):Void {
		if (Inspect.console != null) Inspect.printed(s);
		Sys.print(s);
	}

	public static function consoleLine(values:Array<Dynamic>):String {
		if (Inspect.console != null) Inspect.logged(values);
		return Inspect.format(values);
	}

	public static function uncaught(e:Dynamic):Void {
		var thrown = Frames.thrown(e);
		Inspect.report(e, false);
		var text = try "Uncaught " + Builtins.uncaughtText(e, thrown) catch (_:Dynamic) "Uncaught exception";
		Sys.stderr().writeString(text + "\n");
		Sys.exit(1);
	}

	// Entry points for compiled code (see Frontend).
	public static function libInit():Void Builtins.init();

	// (whether the built-ins are made: a browser worker's instance of the program, running a job, makes them)
	public static function libReady():Bool return @:privateAccess Builtins.ready;

	// (the built-ins a program uses: Builtins.install*, chosen by lower.Features)
	public static function libInstallRegExp():Void Builtins.installRegExp();

	public static function libInstallRegExpProperties():Void Builtins.installRegExpProperties();

	public static function libInstallNormalize():Void Builtins.installNormalize();

	public static function libInstallDate():Void Builtins.installDate();

	public static function libInstallBuffers():Void Builtins.installBuffers();

	public static function libInstallTypedArrays():Void Builtins.installTypedArrays();

	public static function libInstallJson():Void Builtins.installJson();

	public static function libInstallIteratorHelpers():Void Builtins.installIteratorHelpers();

	public static function libInstallPromise():Void Builtins.installPromise();

	public static function libInstallFromAsync():Void Builtins.installFromAsync();

	public static function libInstallSetMethods():Void Builtins.installSetMethods();

	public static function libInstallUri():Void Builtins.installUri();

	public static function libInstallStructuredClone():Void Builtins.installStructuredClone();

	public static function libInstallProxy():Void Builtins.installProxy();

	public static function libInstallReflect():Void Builtins.installReflect();

	public static function libInstallWeakRefs():Void Builtins.installWeakRefs();

	public static function libInstallWebGlobals():Void Builtins.installWebGlobals();

	public static function libInstallNavigator():Void Builtins.installNavigator();

	public static function libInstallStorage():Void Builtins.installStorage();

	public static function libInstallIndexedDb():Void Builtins.installIndexedDb();

	public static function libInstallFetch():Void Builtins.installFetch();

	public static function libInstallServiceWorker():Void Builtins.installServiceWorker();

	public static function libInstallFile():Void Builtins.installFile();

	public static function libInstallWebAssembly():Void Builtins.installWebAssembly();

	public static function libInstallXhr():Void Builtins.installXhr();

	public static function libInstallWebSocket():Void Builtins.installWebSocket();

	public static function libInstallEventSource():Void Builtins.installEventSource();

	public static function libInstallDomIframe():Void Builtins.installDomIframe();

	public static function libInstallStreams():Void Builtins.installStreams();

	public static function libInstallAll():Void Builtins.installAll();

	// eval and Function: source compiled and run when the program runs
	// (helder.js.eval). Only where the frontend defines helder.eval, for a
	// program that needs it: the seed of every other one neither types nor
	// lowers the interpreter. Haxe programs call helder.js.eval.Eval.install.
	#if helder.eval
	public static function libInstallEval():Void helder.js.eval.Eval.install();
	#end

	// Web Workers: only where the frontend defines helder.worker, so programs
	// not referencing Worker neither type nor link the worker/eval runtime.
	#if helder.worker
	public static function libInstallDomWorker():Void helder.js.dom.Workers.install();
	#end

	public static function libInstallDom():Void Builtins.installDom();

	public static function libInstallDomFrames():Void Builtins.installDomFrames();

	public static function libInstallDomOpen():Void Builtins.installDomOpen();

	public static function libInstallDomClipboard():Void Builtins.installDomClipboard();

	public static function libInstallDomCanvas():Void Builtins.installDomCanvas();
	public static function libInstallWebCrypto():Void Builtins.installWebCrypto();

	public static function libInstallDomMessaging():Void Builtins.installDomMessaging();

	public static function libInstallDomStyle():Void Builtins.installDomStyle();

	public static function libInstallDomForms():Void Builtins.installDomForms();

	public static function libInstallWebUrl():Void Builtins.installWebUrl();

	public static function libInstallIntl():Void Builtins.installIntl();

	public static function libInstallBigInt():Void Builtins.installBigInt();

	public static function libInstallDomLocation():Void Builtins.installDomLocation();

	public static function libInstallDomCookie():Void Builtins.installDomCookie();

	public static function libInstallDomDataset():Void Builtins.installDomDataset();

	public static function libInstallDomShadow():Void Builtins.installDomShadow();

	public static function libInstallDomXPath():Void Builtins.installDomXPath();

	public static function libInstallDomCustom():Void Builtins.installDomCustom();

	public static function libInstallDomSelection():Void Builtins.installDomSelection();

	public static function libTypeofGlobal(name:String):String return Builtins.globals.exists(name) ? typeOf(Builtins.globals.get(name)) : "undefined";

	public static function libTypeofNamespace(ns:Dynamic, name:String):String return Lib.hasOwnKey(ns, name) ? typeOf(Lib.get(ns, name)) : libTypeofGlobal(name);

	public static function libGlobal(name:String):Dynamic return Builtins.global(name);

	public static function libFunction(impl:Dynamic, arity:Int, rest:Bool, kind:Int, name:String):Dynamic return Lib.makeFunction(impl, arity, rest, kind, name);

	public static function libClass(name:String, parent:Dynamic, impl:Dynamic, arity:Int, rest:Bool, fields:Dynamic):Dynamic return Lib.makeClass(name, parent, impl, arity, rest, fields);

	// A value its type does not describe, where the program relies on it
	// (strict lowering: values in typed slots are what their types say).
	public static function diverge(expected:String, v:Dynamic, where:String):Dynamic
		return Lib.error("TypeError", where + ": TSHX100: " + Lib.describe(v) + " is not " + expected + " (its TypeScript type does not describe it)");

	// a value into a number slot
	public static function expectNumber(v:Dynamic, where:String):Float {
		if (Std.isOfType(v, Float)) return v;
		diverge("a number", v, where);
		return 0;
	}

	// a value into a boolean slot
	public static function expectBoolean(v:Dynamic, where:String):Bool {
		if (Std.isOfType(v, Bool)) return v;
		diverge("a boolean", v, where);
		return false;
	}

	// a value into a string slot
	public static function expectString(v:Dynamic, where:String):String {
		if (Std.isOfType(v, String)) return v;
		diverge("a string", v, where);
		return "";
	}

	// a string a loop only appends to, built in a buffer (the frontend: s += x)
	public static function libBuffer(s:String):StringBuf {
		var b = new StringBuf();
		b.add(s);
		return b;
	}

	public static function libBufferAdd(b:StringBuf, s:String):Void b.add(s);

	public static function libBuffered(b:StringBuf):String return b.toString();

	// String.prototype.charCodeAt on a string (read-only: Builtins)
	public static function stringCharCodeAt(s:String, pos:Float):Float {
		var i = Math.isNaN(pos) ? 0 : pos < 0 ? Math.fceil(pos) : Math.ffloor(pos);
		return i < 0 || i >= s.length ? Math.NaN : StringTools.fastCodeAt(s, Std.int(i));
	}

	// (at an index below 2^31: a loop counter's)
	public static function stringCharCodeAtInt(s:String, i:Int):Float return i < 0 || i >= s.length ? Math.NaN : StringTools.fastCodeAt(s, i);

	// Math's functions called directly (the frontend: Math.f(...) where the program replaces neither)
	public static function mathSqrt(a:Float):Float return Math.sqrt(a);

	public static function mathAbs(a:Float):Float return Math.abs(a);

	public static function mathFloor(a:Float):Float return Math.ffloor(a);

	public static function mathCeil(a:Float):Float return Math.fceil(a);

	public static function mathRound(a:Float):Float return Numbers.round(a);

	public static function mathTrunc(a:Float):Float return a < 0 ? Math.fceil(a) : Math.ffloor(a);

	public static function mathSign(a:Float):Float return Math.isNaN(a) || a == 0 ? a : a < 0 ? -1 : 1;

	public static function mathUnary(name:String, a:Float):Float return Numbers.math(name, a, 0);

	public static function mathBinary(name:String, a:Float, b:Float):Float return Numbers.math(name, a, b);

	public static function mathMin(a:Float, b:Float):Float return Math.isNaN(a) || Math.isNaN(b) ? Math.NaN : a < b || a == 0 && b == 0 && 1 / a < 0 ? a : b;

	public static function mathMax(a:Float, b:Float):Float return Math.isNaN(a) || Math.isNaN(b) ? Math.NaN : a > b || a == 0 && b == 0 && 1 / a > 0 ? a : b;

	// for-of over an array: the array iterator, unchanged, steps through it by index
	public static function libArrayIterable(o:Dynamic):Bool return Lib.arrayIteration(o);

	public static function libTypedClass(cls:Dynamic, names:Array<String>, get:(JsObject, Int) -> Dynamic, set:(JsObject, Int, Dynamic) -> Void, alloc:JsObject->JsObject):Void {
		var f:JsFunction = cls;
		f.instanceLayout = new Layout(names, get, set);
		f.alloc = alloc;
	}

	// (a typed class: an instance for newTarget, made as Lib.construct does; its runtime Layout; its prototype locked)
	public static function libAllocate(newTarget:Dynamic):Dynamic return Lib.allocate(newTarget, Lib.protoFrom(newTarget, Builtins.ObjectProto));

	public static function libLayoutOf(cls:Dynamic):Dynamic return (cls : JsFunction).instanceLayout;

	// an object type's layout (lower.Reps' object layouts): its set deopts an
	// instance given a value its slot does not take (libDeopt, then libPut)
	public static function libObjectLayout(names:Array<String>, get:(JsObject, Int) -> Dynamic, set:(JsObject, Int, Dynamic) -> Void):Layout {
		if (Layout.deopt == null) Layout.deopt = o -> o.deopt();
		return new Layout(names, get, set, true);
	}

	public static function libDeopt(o:JsObject):Void if (o.layout != null) Layout.deopt(o);

	public static function libObjectProto():Dynamic return Builtins.ObjectProto;

	// an array's element at i for an iteration method, or the hole where it has none (HasProperty)
	public static function libElement(o:Dynamic, i:Float):Dynamic return Lib.has(o, i) ? Lib.get(o, i) : Lib.hole;

	// (an inlined iteration method's receiver: an array of Array.prototype's, nothing of its own beyond its elements)
	public static function libPlainArray(o:Dynamic):Bool return Std.isOfType(o, JsArray) && (o : JsArray).proto == Builtins.ArrayProto && (o : JsArray).shape == Shapes.array;

	// built-ins' methods called directly (Direct): on a plain receiver
	public static function libPlainMap(o:Dynamic, isSet:Bool):Bool return Direct.plainMap(o, isSet);

	public static function libMapGet(m:Dynamic, k:Dynamic):Dynamic return Direct.mapGet(m, k);

	public static function libMapHas(m:Dynamic, k:Dynamic):Bool return Direct.mapHas(m, k);

	public static function libMapSet(m:Dynamic, k:Dynamic, v:Dynamic):Dynamic return Direct.mapSet(m, k, v);

	public static function libArrayIncludes(a:Dynamic, v:Dynamic):Bool return Direct.arrayIncludes(a, v);

	public static function libArrayIndexOf(a:Dynamic, v:Dynamic):Float return Direct.arrayIndexOf(a, v);

	public static function libArrayPush(a:Dynamic, v:Dynamic):Float return Direct.arrayPush(a, v);

	public static function libMapDelete(m:Dynamic, k:Dynamic):Bool return Direct.mapDelete(m, k);

	public static function libMapSize(m:Dynamic):Float return (m : JsMap).count;

	// (for-of over a plain Map or Set by its table: Builtins.iteratorStep's
	// order, the next live entry from i, or -1)
	public static function libMapNext(m:Dynamic, i:Int):Int return Direct.mapNext(m, i);

	public static function libMapKey(m:Dynamic, i:Int):Dynamic return (m : JsMap).keys[i];

	public static function libMapValue(m:Dynamic, i:Int):Dynamic return (m : JsMap).values[i];

	// (what an object layout's typed slots take)
	public static function libIsNumber(v:Dynamic):Bool return Lib.isNumber(v);

	public static function libIsBoolean(v:Dynamic):Bool return Std.isOfType(v, Bool);

	public static function libIsString(v:Dynamic):Bool return Std.isOfType(v, String);

	public static function libNumber(v:Dynamic):Float return v;

	// (a typed class's new instance: its layout, and its shapes' root)
	public static function libSetLayout(o:JsObject, l:Layout):Void o.setLayout(l);

	public static function libLock(o:Dynamic):Void(o : JsObject).locked = true;

	public static function libShadowable(names:String):Void JsObject.shadowable = [for (n in names.split("\n")) n => true];

	public static function libDefineMethod(target:Dynamic, k:Dynamic, fn:Dynamic, kind:Int, enumerable:Bool):Void Lib.defineMethod(target, k, fn, kind, enumerable);

	public static function libDefineField(target:Dynamic, k:Dynamic, v:Dynamic):Void Lib.defineField(target, k, v);

	public static function libSetProto(o:Dynamic, p:Dynamic):Void Lib.setPrototype(o, p);

	public static function libCall(f:Dynamic, thisArg:Dynamic, args:Array<Dynamic>):Dynamic return Lib.call(f, thisArg, args);

	public static function libCallMethod(o:Dynamic, k:Dynamic, args:Array<Dynamic>):Dynamic return Lib.callMethod(o, k, args);

	public static function libCallNamed(o:Dynamic, name:String, args:Array<Dynamic>):Dynamic return Lib.callNamed(o, name, args);

	public static function libConstruct(f:Dynamic, args:Array<Dynamic>, newTarget:Dynamic):Dynamic return Lib.construct(f, args, newTarget);

	public static function libSuperConstruct(cls:Dynamic, args:Array<Dynamic>, newTarget:Dynamic):Dynamic return Lib.superConstruct(cls, args, newTarget);

	public static function libConstructResult(r:Dynamic, self:Dynamic):Dynamic return Lib.isObject(r) ? r : self;

	public static function libSuperGet(home:Dynamic, self:Dynamic, k:Dynamic):Dynamic return Lib.superGet(home, self, k);

	public static function libSuperSet(home:Dynamic, self:Dynamic, k:Dynamic, v:Dynamic):Dynamic return Lib.superSet(home, self, k, v);

	public static function libSuperCall(home:Dynamic, self:Dynamic, k:Dynamic, args:Array<Dynamic>):Dynamic return Lib.call(Lib.superGet(home, self, k), self, args);

	public static function libPrivateGet(o:Dynamic, brand:String):Dynamic return Lib.privateGet(o, brand);

	public static function libPrivateSet(o:Dynamic, brand:String, v:Dynamic):Dynamic return Lib.privateSet(o, brand, v);

	public static function libPrivateDefine(o:Dynamic, brand:String, v:Dynamic, kind:Int):Void Lib.privateDefine(o, brand, v, kind);

	public static function libPrivateHas(o:Dynamic, brand:String):Bool return Lib.privateHas(o, brand);

	public static function libStep(it:Dynamic):Dynamic return Lib.step(it);

	public static function libRestArray(it:Dynamic):Dynamic return Lib.restArray(it);

	// (a rest element of a plain array from index on: its iterator's values)
	public static function libArrayRest(a:Dynamic, from:Float):Dynamic {
		var o:JsArray = a;
		var out = [];
		var i = from;
		while (i < o.length) out.push(Lib.get(o, i++));
		return Lib.array(out);
	}

	public static function libRequireObject(o:Dynamic):Void Lib.requireObject(o);

	public static function libObjectRest(o:Dynamic, used:Array<Dynamic>):Dynamic return Lib.objectRest(o, used);

	public static function libAssignSpread(o:Dynamic, source:Dynamic):Void Lib.assignSpread(o, source);

	public static function libAppend(list:Array<Dynamic>, v:Dynamic):Void list.push(v);

	public static function libAppendAll(list:Array<Dynamic>, source:Dynamic):Void Lib.appendAll(list, source);

	public static function libArray(values:Array<Dynamic>):Dynamic return Lib.array(values);

	// a number array (JsArray's nums) of these numbers
	public static function libNumberArray(nums:Array<Float>):JsArray {
		var a = new JsArray(Builtins.ArrayProto);
		a.nums = nums;
		a.length = nums.length;
		return a;
	}

	// an array of a literal typed number[] whose elements are not all
	// numbers statically: a number array when they are, else an ordinary one
	public static function libArrayNumbers(values:Array<Dynamic>):Dynamic {
		for (v in values) if (!Lib.isNumber(v)) return Lib.array(values);
		return libNumberArray([for (v in values) (v : Float)]);
	}

	// `a.push(v)` on a number array with Array.prototype's push: its new
	// length; -1 where it is not (the call then made as any other)
	public static function libPushNumber(o:JsArray, v:Float):Float {
		if (o.nums == null || o.shape != Shapes.array || o.proto != Builtins.ArrayProto || Builtins.arrayMethodsChanged || !o.extensible) return -1;
		o.nums.push(v);
		return o.length = o.nums.length;
	}

	public static function libObject(keys:Array<Dynamic>, values:Array<Dynamic>):Dynamic return Lib.object(keys, values);

	public static function libGet(o:Dynamic, k:Dynamic):Dynamic return Lib.get(o, k);

	public static function libGetNamed(o:Dynamic, name:String):Dynamic return Lib.getNamed(o, name);

	public static function libPutNamed(o:Dynamic, name:String, v:Dynamic):Dynamic return Lib.putNamed(o, name, v);

	// a property's site (Sites): its record, made when the program starts
	public static function libSiteOf(key:String):Site return new Site(key);

	public static function libGetAt(o:Dynamic, site:Site):Dynamic return Sites.get(o, site);

	public static function libPutAt(o:Dynamic, site:Site, v:Dynamic):Dynamic return Sites.put(o, site, v);

	public static function libCallAt(o:Dynamic, site:Site, args:Array<Dynamic>):Dynamic return Sites.call(o, site, args);

	// (calls of up to three arguments, given as they are: Lib.call1...)
	public static function libCallAt0(o:Dynamic, site:Site):Dynamic return Sites.call0(o, site);

	public static function libCallAt1(o:Dynamic, site:Site, a:Dynamic):Dynamic return Sites.call1(o, site, a);

	public static function libCallAt2(o:Dynamic, site:Site, a:Dynamic, b:Dynamic):Dynamic return Sites.call2(o, site, a, b);

	public static function libCallAt3(o:Dynamic, site:Site, a:Dynamic, b:Dynamic, c:Dynamic):Dynamic return Sites.call3(o, site, a, b, c);

	public static function libCall0(f:Dynamic, thisArg:Dynamic):Dynamic return Lib.call0(f, thisArg);

	public static function libCall1(f:Dynamic, thisArg:Dynamic, a:Dynamic):Dynamic return Lib.call1(f, thisArg, a);

	public static function libCall2(f:Dynamic, thisArg:Dynamic, a:Dynamic, b:Dynamic):Dynamic return Lib.call2(f, thisArg, a, b);

	public static function libCall3(f:Dynamic, thisArg:Dynamic, a:Dynamic, b:Dynamic, c:Dynamic):Dynamic return Lib.call3(f, thisArg, a, b, c);

	// an object literal's shape (its static keys, distinct), and a literal of it
	public static function libShape(keys:Array<String>):Shape return Shapes.literal(keys);

	public static function libLiteral(shape:Shape, values:Array<Dynamic>):Dynamic {
		var o = new JsObject(Builtins.ObjectProto);
		o.shape = shape;
		o.setSlots(values);
		return o;
	}

	public static function libPut(o:Dynamic, k:Dynamic, v:Dynamic):Dynamic return Lib.put(o, k, v);

	public static function libDelete(o:Dynamic, k:Dynamic):Bool return Lib.remove(o, k);

	public static function libHas(o:Dynamic, k:Dynamic):Bool return Lib.has(o, k);

	public static function libIterator(v:Dynamic):Dynamic return Lib.iterator(v);

	public static function libIterate(it:Dynamic):Dynamic return Lib.iterate(it);

	public static function libFinished(v:Dynamic):Bool return v == Lib.finished;

	public static function libIteratorClose(it:Dynamic, threw:Bool):Void Lib.close(it, threw);

	public static function libInstanceOf(v:Dynamic, ctor:Dynamic):Bool return Lib.instanceOf(v, ctor);

	public static function libRelation(a:Dynamic, b:Dynamic, op:String):Bool return Lib.relation(a, b, op);

	public static function libInt(v:Dynamic):Int return Lib.toInt32(v);

	// (ToInt32 of a number: an Int already where it is one)
	public static function numberInt32(v:Float):Int {
		if (v >= -2147483648.0 && v <= 2147483647.0) {
			var i = Std.int(v);
			if (i == v) return i;
		}
		return Lib.toInt32(v);
	}

	public static function libUnsigned(v:Int):Float return v < 0 ? v + 4294967296.0 : v;

	public static function libHole():Dynamic return Lib.hole;

	public static function libIsObject(v:Dynamic):Bool return Lib.isObject(v);

	public static function libGenerator(step:Dynamic):Dynamic return Async.generator(step);

	public static function libRunEventLoop():Void {
		Promises.runEventLoop();
		Builtins.checkAsyncTest();
	}

	public static function libRegExp(source:String, flags:String):Dynamic return Regex.compile(source, flags);

	public static function libModuleNamespace():Dynamic {
		var o = new JsObject(null);
		o.setOwn(Symbols.toStringTag, "Module", Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		return o;
	}

	public static function libTemplateObject(cooked:Array<Dynamic>, raw:Array<Dynamic>):Dynamic return Globals.templateObject(cooked, raw);

	public static function libAsync(step:Dynamic):Dynamic return Promises.async(step);

	public static function libSuspend(g:Dynamic, id:Int, kind:Int, at:String):Void Async.suspend(g, id, kind, at);

	// (no table of lines: where a `new` or a `throw` runs, "" after a `new`)
	public static function libSite(at:String):Void Frames.site = at == "" ? null : at;

	public static function libThrow(v:Dynamic):Dynamic return Frames.throwing(v);

	public static function libAsyncGenerator(step:Dynamic):Dynamic return Promises.asyncGenerator(step);

	public static function libAsyncIterator(v:Dynamic):Dynamic return Promises.asyncIterator(v);

	public static function libResumePoint(g:Dynamic):Int {
		var gen:JsGenerator = g;
		return gen.suspended ? 0 : gen.state;
	}

	public static function libSave(g:Dynamic, locals:Array<Dynamic>):Void {
		var gen:JsGenerator = g;
		gen.frame = locals;
	}

	public static function libRestore(g:Dynamic, i:Int):Dynamic {
		var gen:JsGenerator = g;
		return gen.frame[i];
	}

	public static function libDelegate(it:Dynamic, received:Dynamic, mode:Dynamic):Dynamic return Async.delegate(it, received, mode);

	public static function libNamespaceGet(ns:Dynamic, name:String):Dynamic return Lib.hasOwnKey(ns, name) ? Lib.get(ns, name) : Builtins.global(name);

	public static function libList(v:Dynamic):Array<Dynamic> return Lib.toList(v);

	public static function libForInKeys(o:Dynamic):Dynamic return Lib.forInKeys(o);

	public static function main() {
		// Keep the semantics layer reachable during seed lowering. Reach prunes
		// this entry and helpers unused by the actual TypeScript program afterwards.
		libInit();
		if (libReady()) libHole();
		libInstallRegExp();
		libInstallRegExpProperties();
		libInstallNormalize();
		libInstallDate();
		libInstallBuffers();
		libInstallTypedArrays();
		libInstallJson();
		libInstallIteratorHelpers();
		libInstallPromise();
		libInstallFromAsync();
		libInstallSetMethods();
		libInstallUri();
		libInstallStructuredClone();
		libInstallProxy();
		libInstallReflect();
		libInstallWeakRefs();
		libInstallWebGlobals();
		libInstallNavigator();
		libInstallStorage();
		libInstallIndexedDb();
		libInstallFetch();
		libInstallServiceWorker();
		libInstallFile();
		libInstallWebAssembly();
		libInstallXhr();
		libInstallWebSocket();
		libInstallEventSource();
		libInstallStreams();
		libInstallAll();
		#if helder.eval
		libInstallEval();
		#end
		#if helder.worker
		libInstallDomWorker();
		#end
		libInstallDom();
		libInstallDomFrames();
		libInstallDomOpen();
		libInstallDomClipboard();
		libInstallDomCanvas();
		libInstallWebCrypto();
		libInstallDomMessaging();
		libInstallDomStyle();
		libInstallDomForms();
		libInstallWebUrl();
		libInstallIntl();
		libInstallBigInt();
		libInstallDomLocation();
		libInstallDomIframe();
		libInstallDomCookie();
		libInstallDomDataset();
		libInstallDomShadow();
		libInstallDomXPath();
		libInstallDomCustom();
		libInstallDomSelection();
		libTypeofGlobal("Object");
		libTypeofNamespace(libObject([], []), "x");
		var o = libObject([], []);
		var a = libArray([]);
		libPushNumber(libNumberArray([0]), 0);
		libArrayNumbers([]);
		var f = libGlobal("Object");
		libFunction(() -> null, 0, false, 0, "");
		libClass("", libHole(), () -> null, 0, false, null);
		libTypedClass(f, [], (o, i) -> null, (o, i, v) -> {}, p -> p);
		libSetLayout(o, libLayoutOf(f));
		libObjectLayout([], (o, i) -> null, (o, i, v) -> {});
		if (libPlainArray(a)) libElement(a, 0);
		if (libPlainMap(o, false) && libMapHas(o, null) && libArrayIncludes(a, null)) libMapSet(o, libMapGet(o, null), libArrayIndexOf(a, null));
		if (libIsNumber(libNumber(0)) && libIsBoolean(true) && libIsString("")) libDeopt(libObjectProto());
		mathRound(mathTrunc(mathSign(0)));
		mathSqrt(mathAbs(mathFloor(mathCeil(mathUnary("sin", mathBinary("atan2", mathMin(0, mathMax(0, 0)), 0))))));
		libArrayIterable(a);
		libArrayPush(a, 0);
		libArrayRest(a, 0);
		print(text(libMapDelete(a, 0)));
		print(text(libMapSize(a)));
		print(text(libMapNext(a, 0)));
		print(text(libMapKey(a, 0)));
		print(text(libMapValue(a, 0)));
		expectNumber(0, "");
		expectBoolean(true, "");
		expectString("", "");
		stringCharCodeAt("", 0);
		stringCharCodeAtInt("", 0);
		libBufferAdd(libBuffer(""), libBuffered(libBuffer("")));
		libLock(libAllocate(libLayoutOf(f)));
		libShadowable("");
		diverge("", null, "");
		libDefineMethod(o, "x", f, 0, true);
		libDefineField(o, "x", null);
		libSetProto(o, null);
		libCall(f, null, []);
		libCallMethod(o, "x", []);
		libCallNamed(o, "x", []);
		libConstruct(f, [], f);
		libSuperConstruct(f, [], f);
		libConstructResult(o, o);
		libSuperGet(o, o, "x");
		libSuperSet(o, o, "x", null);
		libSuperCall(o, o, "x", []);
		libPrivateGet(o, "#x");
		libPrivateSet(o, "#x", null);
		libPrivateDefine(o, "#x", null, 0);
		libPrivateHas(o, "#x");
		libStep(libIterator(a));
		libRestArray(libIterator(a));
		libIteratorClose(libIterator(a), false);
		libRequireObject(o);
		libObjectRest(o, []);
		libAssignSpread(o, null);
		libAppend([], null);
		libAppendAll([], a);
		libGet(o, "x");
		var site = libSiteOf("x");
		libPutAt(o, site, libGetAt(o, site));
		libCallAt(o, site, []);
		libCallAt0(o, site);
		libCallAt1(o, site, null);
		libCallAt2(o, site, null, null);
		libCallAt3(o, site, null, null, null);
		libCall0(f, null);
		libCall1(f, null, null);
		libCall2(f, null, null, null);
		libCall3(f, null, null, null, null);
		libLiteral(libShape(["x"]), [null]);
		libPut(o, "x", null);
		libGetNamed(o, "x");
		libPutNamed(o, "x", null);
		libDelete(o, "x");
		libHas(o, "x");
		libIterate(libIterator(a));
		libFinished(null);
		libInstanceOf(null, f);
		uncaught(null);
		libList(a);
		libIsObject(a);
		var g = libGenerator(f);
		libSuspend(g, 1, 0, "");
		libSite("");
		libThrow(null);
		libAsyncGenerator(f);
		libAsyncIterator(a);
		libResumePoint(g);
		libSave(g, []);
		libRestore(g, 0);
		libDelegate(a, null, 0);
		libAsync(f);
		libRunEventLoop();
		libRegExp("a", "g");
		libModuleNamespace();
		libTemplateObject([], []);
		libNamespaceGet(o, "x");
		libForInKeys(o);
		libRelation(0, 1, "<");
		libInt(0);
		numberInt32(0);
		libUnsigned(0);
		libHole();
		print(consoleLine([]));
		print(numberText(modulo(1, 2)));
		print(numberText(power(1, 2)));
		print(consoleText(0));
		print(consoleNumber(0));
		print(text(getUndefined()));
		print(numberText(1));
		print(typeOf(null));
		print(text(truth(null)));
		print(text(strictEq(null, null)));
		print(text(looseEq(null, null)));
		print(text(numeric(null)));
		print(text(add(1, "a")));
		print(concat("", ""));
		print(concat3("", "", ""));
		print(concat4("", "", "", ""));
		print(plusText(null));
		print(text(stringEq("", "")));
		print(text(stringLength("")));
	}
}
