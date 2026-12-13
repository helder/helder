// new F() inside an inlined method (a method returning a new object): the
// constructor inlined there too; an exit inside it (a field's kind changing),
// a constructor that throws, one that returns another object, one replaced.
class V {
  constructor(x, y) { this.x = x; this.y = y }
  sub(o) { return new V(this.x - o.x, this.y - o.y) }
  dot(o) { return this.x * o.x + this.y * o.y }
}
function run(ps, q, m) {
  let s = 0
  for (let r = 0; r < m; r++) for (let i = 0; i < ps.length; i++) s += ps[i].sub(q).dot(q)
  return s
}
const ps = [new V(1, 2), new V(3, 4), new V(5, 6)]
console.log(run(ps, new V(1, 1), 400))
console.log(run(ps, new V(0.5, 1.25), 400))
console.log(run([new V(1, 2), new V('a', 3)], new V(1, 1), 50))
class T { constructor(x) { if (x > 7) throw new RangeError('big'); this.x = x } }
class U { make(x) { return new T(x) } }
function mk(n) {
  const u = new U()
  let s = 0, caught = 0
  for (let i = 0; i < n; i++) {
    try { s += u.make(i % 9).x } catch (e) { caught++ }
  }
  return s + ':' + caught
}
console.log(mk(900))
class R { constructor(x) { if (x < 0) return {x: -x, other: true}; this.x = x } }
class W { make(x) { return new R(x) } }
function rk(n) {
  const w = new W()
  let s = 0
  for (let i = 0; i < n; i++) { const o = w.make(i % 5 - 1); s += o.x + (o.other ? 100 : 0) }
  return s
}
console.log(rk(800))
let K = class { constructor(x) { this.x = x } }
class M { make(x) { return new K(x) } }
function kk(n) {
  const m = new M()
  let s = 0
  for (let i = 0; i < n; i++) { if (i == n >> 1) K = class { constructor(x) { this.x = x * 2; this.z = 1 } }; s += m.make(i).x }
  return s
}
console.log(kk(1000))
