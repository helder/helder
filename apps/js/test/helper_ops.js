// Ops Tier 1 lowers as a helper call each (JitLower.helperOp): for-in/of, spread, delete, in,
// instanceof, regexps, class constructor checks, super, throw, apply, computed keys, run hot
const out = [];
class A { constructor(x) { this.x = x; } get g() { return 'A'; } static s() { return 'sA'; } }
class B extends A { constructor(x) { super(x); } get g() { return super.g + 'B'; } static s() { return super.s() + 'B'; } }
class R { constructor(o) { return o; } }
function f(k) {
	const o = { a: 1, b: k, ['c' + (k & 3)]: 2, m() { return super.toString === Object.prototype.toString; } };
	let keys = '';
	for (const p in o) keys += p;
	let s = 0;
	for (const v of [1, 2, k]) s += v;
	const arr = [0, ...[1, 2], k];
	const d = delete o.a;
	const io = o instanceof Object, inn = 'b' in o, inn2 = 1 in arr;
	const re = /a(b)?/g;
	const t = re.test('xab');
	const b = new B(k);
	let thrown = '';
	try { A(); } catch (e) { thrown = e.constructor.name; }
	try { throw new Error('e' + (k & 1)); } catch (e) { thrown += e.message; }
	const ret = [new R({ z: 1 }).z, new R(5) instanceof R].join('/');
	const ap = Math.max.apply(null, arr);
	const str = String(Symbol.iterator.description) + `${k & 7}`;
	const obj = Object(k & 1 ? 'x' : 3);
	const sp = { ...o, q: 1 };
	return [keys, s, arr.join(':'), d, io, inn, inn2, t, b.x, b.g, B.s(), o.m(), thrown, ret, ap, str, typeof obj, Object.keys(sp).join('')].join(',');
}
let r;
for (let k = 0; k < 4000; k++) r = f(k);
out.push(r);
function g(it) { let n = 0; for (const x of it) { if (x > 5) break; n += x; } return n; }
let gi = 0;
for (let k = 0; k < 3000; k++) gi = g(new Set([1, 2, 3, 6, 7]));
out.push(gi);
console.log(out.join('\n'));
