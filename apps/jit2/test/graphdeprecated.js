// Read caches holding a deprecated shape (--field-reps: a field widened, the
// old shape deprecated, objects migrating when the runtime touches them):
// code specialized on the live shape, old objects still reaching it, and a
// prototype method read through both.
class P {
  constructor(x, y) { this.x = x; this.y = y }
  len() { return this.x + this.y }
}
function sum(ps, m) {
  let s = 0
  for (let r = 0; r < m; r++) for (let i = 0; i < ps.length; i++) s += ps[i].x * 2 + ps[i].len()
  return s
}
const old = [new P(1, 2), new P(3, 4)]
let t = sum(old, 50)
const w = new P(1, 2); w.x = 0.5 // x widened: P's shape deprecated
const mixed = [w, new P(5, 6)]
t += sum(mixed, 200)
t += sum(old, 200) // objects of the deprecated shape
console.log(t)
// a single object migrated, then read in a loop by many sites
const o = {a: 1, b: 2, c: 3}
function rd(q, m) { let s = 0; for (let k = 0; k < m; k++) s += q.a + q.b + q.c; return s }
let u = rd(o, 100)
o.a = 1.25
u += rd(o, 3000) + rd({a: 1, b: 2, c: 3}, 10) + rd({a: 'x', b: 2, c: 3}, 2)
console.log(u)
// a store that widens its own field: the specialized store's miss deprecates
// the shape it was specialized on; the site specializes again
class C { constructor() { this.n = 0; this.m = 1 } bump(d) { this.n += d; return this.m } }
function run(c, m, d) { let s = 0; for (let k = 0; k < m; k++) s += c.bump(k === 500 ? d : 1); return s + c.n }
const c1 = new C()
console.log(run(c1, 1000, 1), run(c1, 1000, 0.5), run(c1, 1000, 'x'), run(new C(), 600, 1))
