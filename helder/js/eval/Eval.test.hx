package helder.js.eval;

import helder.js.Seed;
import helder.tools.test.Test;

// (a source and what it evaluates to, as console.log shows it; "threw ..." what it throws)
private function value(src:String):String {
	Seed.libInit();
	Seed.libInstallAll();
	Seed.libInstallEval();
	return try Seed.consoleText(Eval.run(src)) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

function tests() {
	describe("Eval", () -> {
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
				["x; let x = 1", "threw ReferenceError: Cannot access 'x' before initialization"],
				["const c = 1; c = 2", "threw TypeError: Assignment to constant variable 'c'"],
				["typeof nope + typeof undefined", "undefinedundefined"],
				["function f(a, b = a + 1, ...r) { return a + b + r.length } f(1) + f(1, 1, 1, 1)", "7"],
				["Math.max(...[1, 5, 3]) + [0, ...[1, 2]].length + Object.keys({...{a: 1}, b: 2}).length", "10"],
				["function f() { return arguments.length + arguments[1] } f(1, 2, 3)", "5"],
				["var a = [1, 2]; a[1] += 5; a[0]++; ++a[0]; a.join()", "3,7"],
				["var o = {n: null}; o.n ??= 4; o.n ||= 5; o.n &&= 6; o.n", "6"],
				["1 +", "threw SyntaxError: unexpected end of input (line 1)"],
				["2 ** 3 ** 2 + (7 >>> 1) + (-7 >> 1) + (1 << 4) + (5 & 3) + (5 | 3) + (5 ^ 3)", "541"],
				["var f = function g() { return typeof g }; f()", "function"],
				["do { var i = (i || 0) + 1 } while (i < 5); i", "5"],
				["void 0 === undefined && !('a' in {}) && delete {}.x", "true"],
				["function T(strings, ...v) { return strings.raw.join('|') + v.join() } T`a${1}b\\n${2}`", "a|b\\n|1,2"],
				["new.target", "threw SyntaxError: new.target only allowed within functions (line 1)"],
				["function F() { return new.target === F } new F() instanceof F && F() === false", "true"],
			];
			for (c in cases) equals(value(c[0]), c[1]);
		});
	});
}
