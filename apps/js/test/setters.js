// setters called from compiled code: own and inherited, values of each kind,
// one that throws, one replaced, a getter-only accessor
class G {
  constructor() { this._v = 0; this.log = 0 }
  get v() { return this._v }
  set v(x) { this._v = x; this.log++ }
}
class H extends G { set w(x) { if (x === 13) throw new Error('w ' + x); this._v = -x } get w() { return this._v } }
const o = {_n: 1, set n(x) { this._n = x * 2 }, get n() { return this._n }}
const ro = {get r() { return 5 }}
function run(g, h, k) {
  g.v = k
  g.v = k / 2
  g.v = 'k' + k
  h.v = {k}
  try { h.w = k } catch (e) { g.log += 100 }
  o.n = k
  ro.r = k
  return g.v.length + h.v.k + h.w + o.n + ro.r + g.log
}
const g = new G(), h = new H()
let t = 0
for (let k = 0; k < 400; k++) t += run(g, h, k)
console.log(t, g.log, h.log, o.n)
Object.defineProperty(G.prototype, 'v', {set(x) { this._v = 'replaced' }, get() { return this._v }})
for (let k = 0; k < 50; k++) run(g, h, k)
console.log(g.v, h.v, g.log)
'use strict'
