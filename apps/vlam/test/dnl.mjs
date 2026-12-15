// compiled code's direct calls to compiled code that calls out (a module: strict):
// arrays and objects made on the way (collections with references live in
// the caller), a chain of them, this, a bail mid-way that the interpreter
// finishes, a value of another kind than before, a throw through them all
function mix(s, x) { s = s * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = s % 1000 + x * 2; s = (s * 7 + 3) % 4093; return s - (s >> 2) }
function pair(x) { const a = [x, x + 1]; let s = a[0] + a[1]; s = s * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = s % 1000 + x * 2; s = (s * 7 + 3) % 4093; return s - (s >> 2) }
function box(x) { const b = {v: x, w: [x, x * 2]}; let s = b.w[1] - b.v; s = s * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = (s * 7 + 3) % 4093; b.v = s; return b }
function chain(x) { let s = pair(x) + box(x).w[0]; s = s * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = s % 1000 + x * 2; s = (s * 7 + 3) % 4093; s = s - (s >> 2); return mix(s, x) }
const o = {k: 3, scaled(x) { const t = [this.k, x]; let s = t[0] * t[1]; s = s * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = s % 1000 + x * 2; s = (s * 7 + 3) % 4093; return s - (s >> 2) }}
function maybe(x) { const a = [x, 1]; let s = a[0] * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = s % 1000 + x * 2; s = (s * 7 + 3) % 4093; if (x > 1000) return s + 0.5; return s - (s >> 2) }
function thrower(x, at) { const a = [x, 2]; let s = a[0] * 3 - x; s = (s ^ 5) + (s & 7) - (s | 1); s = s % 1000 + x * 2; s = (s * 7 + 3) % 4093; if (x === at) throw new Error('t' + a[0]); return s - (s >> 2) }
function outer(n, at) {
  let s = 0, keep = {n}, list = []
  for (let i = 0; i < n; i++) {
    s += pair(i) + chain(i) + o.scaled(i) + box(i).v + maybe(i) + thrower(i, at)
    if (i % 64 === 0) list.push(box(i))
  }
  return s + keep.n + list.length + list[list.length - 1].v
}
function guarded(n, at) {
  try { return outer(n, at) } catch (e) { return e.message }
}
let t = 0
for (let r = 0; r < 30; r++) t += guarded(400, -1)
console.log(t, guarded(1200, -1), guarded(400, 333))
