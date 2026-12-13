// An inlined method's exit (a kind or shape its code did not expect) leaves
// the caller too, after the call: the loop's rest in the baseline, with the
// method's result; an exit whose baseline then throws; a constructor's.
class P { constructor(x) { this.x = x } get2() { return this.x * 2 } }
function sum(ps, n) {
  let s = 0
  for (let r = 0; r < n; r++) for (let i = 0; i < ps.length; i++) s += ps[i].get2() + i
  return s
}
const ps = [new P(1), new P(2), new P(3)]
console.log(sum(ps, 300))
ps[1].x = 2.5
console.log(sum(ps, 300))
ps[2].x = 'z'
console.log(sum(ps, 3))
const q = {x: 4, get2: P.prototype.get2}
console.log(sum([new P(1), q, new P(2)], 200))
function thrower(o) { if (o.x > 5) throw new Error('x ' + o.x); return o.x }
function tsum(xs) {
  let s = 0, caught = 0
  for (let i = 0; i < xs.length; i++) {
    try { s += thrower(xs[i]) } catch (e) { caught++ }
  }
  return s + '/' + caught
}
const xs = []
for (let i = 0; i < 2000; i++) xs.push({x: i % 7})
console.log(tsum(xs))
xs[1000] = {x: 0.5}
xs[1001] = {y: 1, x: 9}
console.log(tsum(xs))
function V(a) { this.a = a; this.b = a + 1 }
V.prototype.add = function (o) { return new V(this.a + o.a) }
function vs(n, z) {
  let v = new V(0), one = new V(1)
  for (let i = 0; i < n; i++) { v = v.add(i == z ? new V(0.5) : one) }
  return v.a + ':' + v.b
}
console.log(vs(500, -1), vs(500, 250), vs(10, 3))
