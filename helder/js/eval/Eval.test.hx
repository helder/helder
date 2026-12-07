package helder.js.eval;

import helder.js.Seed;
import helder.tools.test.Test;

// (a source and what it evaluates to, as console.log shows it; "threw ..." what it throws)
private function value(src:String):String {
	Seed.libInit();
	Seed.libInstallAll();
	Eval.install();
	return try Seed.consoleText(Eval.run(src)) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

function tests() {
	describe("Eval", () -> {
		test("a with of more constants than operations have numbers", () -> {
			var body = [for (i in 0...75) "q" + i + " = 1;"].join("");
			equals(value("var m = {a: 1}; with (m) { for (var p in m) {" + body + "} } q74"), "1");
		});
		test("sources and their values", () -> {
			var cases = [
				["1+2", "3"],
				["var make = function(n) { return function() { n = n + 1; return n } }; var c = make(10); c(); c()", "12"],
				["var o = {a: 1, b: [1, 2, 3], f(x) { return this.a + x }}; o.f(41) + o.b.length", "45"],
				["function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2) } fib(20)", "6765"],
				["[3, 1, 2].map(x => x * 2).sort().join('-')", "2-4-6"],
				["function P(x) { this.x = x } P.prototype.get = function() { return this.x }; new P(7).get()", "7"],
				["JSON.stringify({a: [1, 'two', null], b: typeof eval})", '{"a":[1,"two",null],"b":"function"}'],
				["try { null.x } catch (e) { e instanceof TypeError ? 'T' : 'other' }", "T"],
				["var s = 0; for (var i = 0; i < 10; i++) { if (i % 2) continue; s += i } s", "20"],
				["new Map([[1, 'a']]).get(1) + Math.max(1, 2) + 'x'.repeat(3)", "a2xxx"],
				["eval('eval(\"6*7\")')", "42"],
				["new Function('a', 'b', 'return a+b')(3, 4)", "7"],
				["var fs = []; for (let i = 0; i < 3; i++) fs.push(() => i); fs.map(f => f()).join()", "0,1,2"],
				["var r = ''; for (var k in {a: 1, b: 2}) r += k; for (const v of [1, 2]) r += v; r", "ab12"],
				["var x = 0; switch (2) { case 1: x = 1; case 2: x = 2; case 3: x += 10; break; default: x = 99 } x", "12"],
				["function f() { try { return 1 } finally { g = 2 } } var g = 0; f() + g", "3"],
				["outer: for (var i = 0; i < 3; i++) for (var j = 0; j < 3; j++) if (j == 1) continue outer; else if (i == 2) break outer; i + ':' + j", "2:0"],
				["var a = 5; `a=${a + 1} b=${'x'}`", "a=6 b=x"],
				["/a(b+)c/.exec('xabbc')[1]", "bb"],
				["var o = {get x() { return 3 }, set x(v) { this.y = v }}; o.x = 4; o.x + o.y", "7"],
				["{ let x = 1; { let x = 2 } x }", "1"],
				// (a block's function is the function's variable too, unless a let has its name: Annex B.3.3)
				["(function() { if (true) { function f() { return 1 } } return f() })()", "1"],
				["(function() { { function f() { return 1 } } let f = 2; return f })()", "2"],
				["try { throw 5 } catch (caught5) { eval('var caught5') } typeof caught5", "undefined"],
				["<!-- a comment\n1\n--> another", "1"],
				["(function f( a ) { /* b */ }).toString()", "function f( a ) { /* b */ }"],
				["Number.isInteger('5')", "false"],
				["'stra\u00dfe'.toUpperCase()", "STRASSE"],
				["Math.sumPrecise([1e20, 0.1, -1e20])", "0.1"],
				["Object.getPrototypeOf(function* () {}).constructor('a', 'yield a')(4).next().value", "4"],
				["Array.from({length: 2, 0: 1, 1: 2}, x => x * 2).join()", "2,4"],
				["x; let x = 1", "threw ReferenceError: Cannot access 'x' before initialization"],
				["const c = 1; c = 2", "threw TypeError: Assignment to constant variable 'c'"],
				["typeof nope + typeof undefined", "undefinedundefined"],
				["var o = {}; o.missing(1)", "threw TypeError: o.missing is not a function"],
				["var notCalled; notCalled()", "threw TypeError: notCalled is not a function"],
				["function f(a, b = a + 1, ...r) { return a + b + r.length } f(1) + f(1, 1, 1, 1)", "7"],
				["Math.max(...[1, 5, 3]) + [0, ...[1, 2]].length + Object.keys({...{a: 1}, b: 2}).length", "10"],
				["function f() { return arguments.length + arguments[1] } f(1, 2, 3)", "5"],
				["var a = [1, 2]; a[1] += 5; a[0]++; ++a[0]; a.join()", "3,7"],
				["var o = {n: null}; o.n ??= 4; o.n ||= 5; o.n &&= 6; o.n", "6"],
				["1 +", "threw SyntaxError: unexpected end of input (line 1, column 4)"],
				["var r = async function (e) { return e * 2 }(21); typeof r.then", "function"],
				["var o = {396211(e) { return e }, 'a b'(x) { return x }, get 1() { return 3 }}; o[396211](4) + o['a b'](5) + o[1]", "12"],
				["2 ** 3 ** 2 + (7 >>> 1) + (-7 >> 1) + (1 << 4) + (5 & 3) + (5 | 3) + (5 ^ 3)", "541"],
				["var f = function g() { return typeof g }; f()", "function"],
				["do { var i = (i || 0) + 1 } while (i < 5); i", "5"],
				["void 0 === undefined && !('a' in {}) && delete {}.x", "true"],
				["function T(strings, ...v) { return strings.raw.join('|') + v.join() } T`a${1}b\\n${2}`", "a|b\\n|1,2"],
				["new.target", "threw SyntaxError: new.target only allowed within functions (line 1, column 5)"],
				["function F() { return new.target === F } new F() instanceof F && F() === false", "true"],
				["var [a, , b = 5, ...r] = [1, 2, undefined, 4, 5]; a + b + r.length", "8"],
				["var {x, y: {z = 3} = {}, ...rest} = {x: 1, p: 2, q: 3}; x + z + Object.keys(rest).join()", "4p,q"],
				["var a, b; [a, b] = [1, 2]; [a, b] = [b, a]; ({a: b} = {a: 9}); a + \":\" + b", "2:9"],
				["function f({a, b = 2}, [c] = [3]) { return a + b + c } f({a: 1})", "6"],
				["class A { #p = 1; static s = 2; x = 3; constructor(y) { this.y = y } get p() { return this.#p } #m() { return 10 } m() { return this.#m() + this.#p } static t() { return A.s } } var o = new A(4); o.p + o.x + o.y + o.m() + A.t()", "21"],
				["class A { constructor() { this.a = 1 } hi() { return \"A\" } } class B extends A { constructor() { super(); this.b = 2 } hi() { return super.hi() + \"B\" } } var b = new B(); b.hi() + b.a + b.b + (b instanceof A)", "AB12true"],
				["class E extends Error {} var e = new E(\"m\"); (e instanceof Error) + e.message + e.constructor.name", "truemE"],
				["function* g() { var x = yield 1; yield x * 2; return 3 } var it = g(); [it.next().value, it.next(5).value, it.next().value, it.next().done].join()", "1,10,3,true"],
				["function* g() { yield* [1, 2]; yield* h() } function* h() { yield 3 } [...g()].join()", "1,2,3"],
				["var o = {a: {b: null}}; [o?.a?.b?.c, o.x?.y, o.a?.[\"b\"], o.f?.()].join(\"|\")", "|||"],
				["var s = 0; for (const [k, v] of new Map([[1, 2]])) s = k + v; s", "3"],
				["class C { static #n = 0; static inc() { return ++C.#n } static { C.inc() } } C.inc()", "2"],
				["class D { [(\"a\" + 1)]() { return 7 } static [\"s\"] = 8 } new D().a1() + D.s", "15"],
				["class P { #x = 1; static has(o) { return #x in o } } P.has(new P()) + \":\" + P.has({})", "true:false"],
				["var log = []; async function f() { log.push(1); await null; log.push(3); return 4 } var p = f(); log.push(2); log.join()", "1,2"],
				["class K { static name2 = this.name } K.name2", "K"],
				["var f = class {}; var g = function () {}; var h = () => {}; f.name + g.name + h.name", "fgh"],
				["function* g() { try { yield 1; yield 2 } finally { done = true } } var done = false; for (var v of g()) break; done", "true"],
				["class A { m() { return 1 } } class B extends A { m() { var f = () => super.m(); return f() + 1 } } new B().m()", "2"],
				["var {length} = \"abc\"; length", "3"],
			];
			for (c in cases) equals(value(c[0]), c[1]);
		});
		test("a script of many global vars", () -> {
			value("1");
			var src = [for (i in 0...200) 'var many$i = $i;'].join("\n") + "\nmany199";
			equals(Seed.consoleText(Eval.script(src, "many.js")), "199");
		});
		test("an error's stack names the script's frames", () -> {
			value("1");
			var src = "function f() {\n  throw new Error('x')\n}\nfunction g() { return [1].map(() => f()) }\ntry { g() } catch (e) { e.stack }";
			equals(Seed.consoleText(Eval.script(src, "https://a.test/s.js")), "Error: x\n    at f (https://a.test/s.js:2:9)\n    at https://a.test/s.js:4:37\n    at g (https://a.test/s.js:4:27)\n    at https://a.test/s.js:5:7");
			equals(value("try { null.x } catch (e) { e.stack.split('\\n').length > 1 }"), "true");
		});
		test("SIMD/SWAR lexer boundary cases for strings, templates, comments, and skipParens", () -> {
			var tail = "yyyyyyyyyyyyyyyyyy";
			for (lane in 0...18) {
				var pad = StringTools.lpad("", "x", lane);
				// Plain string & escaped string crossing 16-byte SIMD boundaries (1-byte & 2-byte)
				equals(value('"$pad$tail".length'), Std.string(lane + tail.length));
				equals(value('"$pad\\n$tail".indexOf("\\n")'), Std.string(lane));
				equals(value('"あ$pad\\t$tail".indexOf("\\t")'), Std.string(lane + 1));
				// Template literal with ${}, CRLF normalization, and escapes at every lane
				equals(value('`$pad$${1}$tail`'), pad + "1" + tail);
				equals(value('`$pad\r\n$tail`.indexOf("\\n")'), Std.string(lane));
				// Line comments with \n, \r, \u2028
				equals(value('1 // $pad$tail\n + 2'), "3");
				equals(value('1 // あ$pad$tail\u{2028} + 4'), "5");
				// Block comments: single-line (no ASI) vs multi-line (triggers ASI via gotLf!)
				equals(value('(function(){ return /* $pad * $tail */ 7 })()'), "7");
				equals(value('(function(){ return /* $pad\n$tail */ 7 })()'), "undefined");
				equals(value('(function(){ return /* あ$pad\u{2028}$tail */ 7 })()'), "undefined");
			}
			// skipParens lookahead over long strings, templates, and comments
			equals(value('((a = "0123456789abcdef0123456789abcdef\\"x", b = `0123456789abcdef$${1}0123456789abcdef`) => /* 0123456789abcdef0123456789 */ a.length + b.length)()'), "67");
		});
		test("Annex B escape() and unescape() (ECMA-262 B.2.1.1 / B.2.1.2 Test262 cases)", () -> {
			equals(value("escape.length + ':' + escape.name + ':' + unescape.length + ':' + unescape.name"), "1:escape:1:unescape");
			// 69 safe ASCII chars unchanged
			equals(value('escape("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@*_+-./")'),
				"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@*_+-./");
			// <= 0xFF -> %XX uppercase hex
			equals(value('escape(" !#$%&()=,;?[]^{}|~\\x00\\xff")'),
				"%20%21%23%24%25%26%28%29%3D%2C%3B%3F%5B%5D%5E%7B%7D%7C%7E%00%FF");
			// > 0xFF -> %uXXXX uppercase hex (including surrogate pairs as two UTF-16 code units, lone surrogates allowed)
			equals(value('escape("\\u0100\\u3042\\uD800\\uDC00\\uD83D")'), "%u0100%u3042%uD800%uDC00%uD83D");
			equals(value("escape()"), "undefined");
			equals(value("unescape()"), "undefined");
			// unescape decodes %XX and %uXXXX (case-insensitive hex, lowercase u only)
			equals(value('unescape("%20%2f%2F%ff%u0100%u3042%ud800%udc00") === " //\\u00ff\\u0100\\u3042\\uD800\\uDC00"'), "true");
			// invalid/truncated escapes preserved verbatim (never throws URIError)
			equals(value('unescape("% %1 %ZZ %U0041 %u123 %u123g %u0041")'), "% %1 %ZZ %U0041 %u123 %u123g A");
			equals(value('unescape(escape("hello world! \\u00e9 \\u4e2d \\uD83D\\uDE00")) === "hello world! \\u00e9 \\u4e2d \\uD83D\\uDE00"'), "true");
		});
		test("ES6 class constructors satisfy IsCallable (bind, JSON.stringify, Object.defineProperty)", () -> {
			equals(value('class Box { constructor(a, b) { this.v = a + b; } } const B = Box.bind(null, 10); new B(5).v'), "15");
			equals(value('class C {} const B = C.bind(null); try { B(); "ok" } catch (e) { e instanceof TypeError }'), "true");
			equals(value('JSON.stringify(class {}) === undefined'), "true");
			equals(value('const o = {}; Object.defineProperty(o, "k", { get: class {} }); typeof Object.getOwnPropertyDescriptor(o, "k").get'), "function");
		});
	});
}
