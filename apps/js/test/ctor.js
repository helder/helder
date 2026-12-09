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

// super chains: newTarget not the function called, read or not, fields, this before super
class K { constructor(s) { this.s = s } }
class KT { constructor() { this.t = new.target.name } }
class B1 extends K { constructor(a, s) { super(s); this.a = a } }
class B2 extends B1 { f = 9; constructor(a) { super(a, 's'); this.b = a + 1 } }
class T1 extends KT { constructor() { super(); this.u = new.target === T1 } }
class T2 extends T1 {}
class Early extends K { constructor(x) { if (x > 250) this.x = x; super(x) } }
class Ret extends K { constructor(x) { super(x); if (x > 250) return {r: x}; if (x > 240) return } }
function Pl(s) { this.p = s }
class FromPlain extends Pl { constructor(s) { super(s); this.q = 1 } }

function chains(n) {
  const out = []
  for (let i = 0; i < n; i++) {
    const b = new B2(i), t = new T2(), u = new T1(), f = new FromPlain(i)
    let e = 'ok'
    try { new Early(i) } catch (err) { e = err.constructor.name }
    const r = new Ret(i)
    if (i % 50 === 0 || i > 238) out.push(JSON.stringify([b, t, u, f, e, r, b instanceof K, t instanceof KT]))
  }
  return out.join('\n')
}
console.log(chains(300))
