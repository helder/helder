// `new` from compiled code: this, what a constructor returns, new.target,
// classes and their fields, prototypes replaced or not objects

function P(x, y) { this.x = x; this.y = y }
P.prototype.sum = function () { return this.x + this.y }
function R(x) { this.x = x; return {r: x} }
function N(x) { this.x = x; return 7 }
function T() { this.t = new.target === T }
function E(x) { if (x > 250) throw new Error('big ' + x); this.x = x }
class Q { constructor(x) { this.x = x } get twice() { return this.x * 2 } }
class F { y = 5; constructor(x) { this.x = x + this.y } }
class D extends Q { constructor(x) { super(x); this.d = 1 } }
function Odd(x) { this.x = x }

function run(n) {
  let s = 0, t = 0, e = 0
  for (let i = 0; i < n; i++) {
    const p = new P(i, 1)
    s += p.sum() + new R(i).r + new N(i).x + new Q(i).twice + new F(i).x + new D(i).d
    if (new T().t) t++
    try { s += new E(i).x } catch (err) { e++ }
    s += p instanceof P ? 1 : 0
  }
  return [s, t, e]
}

for (let i = 0; i < 20; i++) run(200)
console.log(run(300).join())
P.prototype = {sum() { return -1 }}
console.log(run(10).join(), Object.getPrototypeOf(new P(1, 2)) === P.prototype)
Odd.prototype = 3
const o = (() => { let r; for (let i = 0; i < 300; i++) r = new Odd(i); return r })()
console.log(Object.getPrototypeOf(o) === Object.prototype, o.x)
const arrow = () => 1
try { (() => { for (let i = 0; i < 300; i++) new arrow() })() } catch (err) { console.log(err.constructor.name) }
try { (() => { for (let i = 0; i < 300; i++) Q(i) })() } catch (err) { console.log(err.constructor.name) }
