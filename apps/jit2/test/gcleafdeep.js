// A deep recursion whose frames hold references to young objects, then a
// collection while the stack is shallow, then a recursion as deep whose
// frames keep numbers in registers (their words unwritten) and allocate
// before writing them. Before compiled code raised rt_sp_hw to its frame's
// extent at entry (EXPERIMENTS E32-A9), the second recursion's frames could
// hold the first's references, which the collection between had moved, and
// a collection in it scanned them as roots.
class Box { constructor(v, next) { this.v = v; this.next = next } }
function deepA(n, o) {
  if (n === 0) return o.v
  const a = new Box(n, o), b = new Box(n + 1, a), c = {a, b}, d = [b, c, a]
  return deepA(n - 1, d[0]) + c.a.v - b.v + d.length
}
function deepB(n) {
  if (n === 0) return 1
  let a = n * 3, b = n + 7, c = a ^ b, d = (a & 5) + (b | 2), e = c - d
  const o = new Box(a + e, null)
  const p = new Box(b, o)
  return deepB(n - 1) + p.next.v + c - d
}
function churn(k) {
  let t = null
  for (let i = 0; i < k; i++) t = new Box(i, i & 3 ? t : null)
  return t === null ? 0 : t.v
}
let total = 0
for (let r = 0; r < 300; r++) {
  const depth = 40 + (r * 7) % 60
  total += deepA(depth, new Box(r, null))
  total += churn(50 + (r % 13) * 20)
  total += deepB(depth)
}
console.log(total)
