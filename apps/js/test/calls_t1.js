// Calls through Tier 1 (JitLower.call): direct calls of the one function a site saw with fewer and more
// arguments than it takes, arguments objects, methods and this, recursion, 7+ arguments, polymorphic
// sites, builtins (seen and speculated on at cold sites), exceptions through calls; run hot
function add3(a, b, c) { return (a | 0) + (b | 0) + (c === undefined ? 100 : c); }
function va() { let s = 0; for (let i = 0; i < arguments.length; i++) s += arguments[i]; return s + arguments.length * 1000; }
function many(a, b, c, d, e, f, g, h) { return a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7 + (h === undefined ? -1 : h); }
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
function thrower(x) { if (x % 1000 === 999) throw new Error('t' + x); return x; }
const obj = { k: 3, m(x) { return this.k * x; }, n() { return this; } };
class P { constructor(v) { this.v = v; } get2() { return this.v * 2; } }
const fns = [x => x + 1, x => x * 2, function (x) { return this === undefined ? x : -x; }, Math.abs];
function cold(c, a, s) {
	let r = 0;
	if (c) r = Math.max(a, 3) + Math.min(a, 3) + Math.pow(2, 3) + Math.floor(a / 2) + (Array.isArray(s) ? 1 : 0) + s.length;
	return r;
}
let out = [];
let t = 0, e = 0;
for (let i = 0; i < 20000; i++) {
	t += add3(i) + add3(i, 1) + add3(i, 1, 2) + add3(i, 1, 2, 3, 4);
	t += va() + va(1) + va(1, 2, 3) + va(1, 2, 3, 4, 5, 6, 7, 8, 9);
	t += many(1, 2, 3, 4, 5, 6, 7) + many(1, 2, 3, 4, 5, 6, 7, 8) + many(1, 2, 3, 4, 5, 6, 7, 8, 9);
	t += obj.m(i & 7) + (obj.n() === obj ? 1 : 0) + new P(i).get2();
	t += fns[i & 3](i);
	try { t += thrower(i); } catch (x) { e++; }
	if (i === 19000) t += cold(true, 7, [1, 2]);
	else t += cold(false, 0, null);
}
out.push(t, e, fib(20));
console.log(out.join(' '));
