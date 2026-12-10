function f(a, b) { return [arguments.length, a, arguments[1], [...arguments].join()] }
console.log(f(), f(1), f(1, 2, 3, 4, 5, 6, 7), f(...'abcdefghij'))
function g(a) { a = 9; return arguments[0] }
console.log(g(1), g())
function h() { 'use strict'; return Object.keys(arguments).length + typeof arguments.callee }
try { console.log(h(1, 2)) } catch (e) { console.log(e.constructor.name) }
const original = Array.prototype.values
Array.prototype.values = function () { return 'replaced' }
function k() { return arguments[Symbol.iterator] === original }
console.log(k(1, 2))
class P { constructor(...xs) { this.xs = xs; this.n = arguments.length } }
class Q extends P {}
class R extends P { constructor(a, ...more) { super(a, ...more, 'r'); this.more = more } }
function Old() { this.n = arguments.length; this.last = arguments[arguments.length - 1] }
let out = []
for (let i = 0; i < 3000; i++) {
  const q = new Q(i, 2), r = new R(i, 1, 2), o = new Old(1, i)
  if (i % 1000 == 0) out.push(q.xs.join(), q.n, r.xs.join(), r.more.join(), r.n, o.n, o.last)
}
console.log(out.join(' '))
function deep(n, ...xs) { return n == 0 ? xs.length + arguments.length : deep(n - 1, ...xs, n) }
let t = 0
for (let i = 0; i < 2000; i++) t += deep(20)
console.log(t)
function thrower(...xs) { if (xs.length > 2) throw new Error('x' + arguments.length); return xs.length }
let caught = 0
for (let i = 0; i < 3000; i++) try { caught += thrower(...Array(i % 5).fill(0)) } catch (e) { caught += e.message.length }
console.log(caught)
// length read from compiled code: arguments, a plain object's, a typed array's, a getter's, a function's
function lens(o) { return o.length }
function count() { return arguments.length }
let lsum = 0
const lobjs = [{length: 3}, new Uint8Array(5), {get length() { return 7 }}, function (a, b) {}, 'abc', [1, 2], {}, {length: 'x'}]
for (let i = 0; i < 400; i++) for (const o of lobjs) { const v = lens(o); lsum += typeof v == 'number' ? v : 0 }
for (let i = 0; i < 400; i++) lsum += count(1, 2, 3) + count() + count(...[1, 2, 3, 4, 5])
console.log(lsum, lens({}), lens({length: 'x'}))
