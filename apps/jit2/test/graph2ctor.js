// --graph2 (E35): new, instanceof, in and throw in Graph's code: this from
// the site's cache or the runtime, an object a constructor returns, an
// exception passed to a caller's catch.
function V(x, y) { this.x = x; this.y = y }
function W(x) { if (x > 150) return {x: -x, y: 0}; this.x = x; this.y = 1 }
function make(n) {
  let s = 0, last = null
  for (let i = 0; i < n; i++) {
    const v = new V(i, i * 0.5)
    const w = new W(i)
    s += v.x + v.y + w.x + w.y
    if (w instanceof W) s += 1
    if ("y" in v) s += 2
    last = v
  }
  return s + (last instanceof V ? 1 : 0)
}
let t = 0
for (let r = 0; r < 60; r++) t += make(r * 4)
console.log(t)

// a constructor that changes: another class at the same site
function U(x) { this.x = x; this.z = 3 }
function build(F, n) {
  let s = 0
  for (let i = 0; i < n; i++) { const o = new F(i); s += o.x + (o instanceof V ? 10 : 0) }
  return s
}
let b = 0
for (let r = 0; r < 100; r++) b += build(r < 80 ? V : U, 30)
console.log(b)

// throw from a hot loop, caught by the caller
function check(a, lim) {
  let s = 0
  for (let i = 0; i < a.length; i++) {
    if (a[i] > lim) throw new Error("big " + a[i])
    s += a[i]
  }
  return s
}
const arr = []
for (let i = 0; i < 40; i++) arr.push(i)
let c = 0, caught = 0
for (let r = 0; r < 200; r++) {
  try { c += check(arr, r < 150 ? 100 : 30) } catch (e) { caught++; if (r === 199) console.log(e.message) }
}
console.log(c, caught)

// in with a key that is missing or on the prototype; instanceof a non-function throws
function keys(o, n) {
  let s = 0
  for (let i = 0; i < n; i++) { if ("x" in o) s++; if ("hasOwnProperty" in o) s += 2; if ("q" in o) s += 4 }
  return s
}
let k = 0
for (let r = 0; r < 100; r++) k += keys(r & 1 ? {x: 1} : {q: 2}, 20)
console.log(k)
function bad(o, f, n) { let s = 0; for (let i = 0; i < n; i++) if (o instanceof f) s++; return s }
let e2 = 0
for (let r = 0; r < 100; r++) { try { e2 += bad({}, r < 90 ? Object : 5, 10) } catch (e) { e2 += 1000 } }
console.log(e2)
