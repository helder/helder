// Loop-invariant guards hoisted to preheaders (E32-A2): the hoisted guard
// failing on entry, OSR into such a loop, an invariant local whose shape a
// call in the loop changes, and induction bounds near 2^31.
function dotFlat(a, b, n, i) {
  let s = 0
  for (let k = 0; k < n; k++) s += a[i * n + k] * b[k * n + i]
  return s
}
const n = 12, A = [], B = []
for (let q = 0; q < n * n; q++) { A.push(q % 5 + 0.5); B.push((q * 3) % 7) }
let acc = 0
for (let r = 0; r < 400; r++) acc += dotFlat(A, B, n, r % n)
console.log(acc)
// the invariant array no longer an array, a hole, an int product overflowing
const C = A.slice(); C[5] = undefined
console.log(dotFlat(C, B, n, 0), dotFlat({length: 0}, B, 0, 0))
const big = []; big[3] = 1.5
console.log(dotFlat(big, B, 1, 3))
console.log(dotFlat(A, B, 46341, 46341))

// one long call: OSR into the loop, then the hoisted guards' values change
function long(a, m) {
  let s = 0
  for (let r = 0; r < m; r++) {
    for (let k = 0; k < a.length; k++) s += a[k]
    if (r === m - 3) a = ['x', 'y']
  }
  return s
}
console.log(long([1, 2, 3, 4], 5000))

// an invariant local's layout changed by a call inside the loop
function P() { this.x = 1; this.y = 2 }
function touch(o, k) { if (k === 50) o.z = 3 }
function shapeLoop(o, m) {
  let s = 0
  for (let k = 0; k < m; k++) { s += o.x + o.y; touch(o, k); s += o.z === undefined ? 0 : o.z }
  return s
}
let sl = 0
for (let r = 0; r < 200; r++) sl += shapeLoop(new P(), 80)
console.log(sl)

// induction variables at the int32 edges
function edges(lo, hi) {
  let c = 0, last = 0
  for (let k = lo; k < hi; k++) { c++; last = k * 2 + (k * 3 - k) }
  return c + ':' + last
}
for (let r = 0; r < 200; r++) edges(0, 10)
console.log(edges(2147483640, 2147483647), edges(-2147483648, -2147483640), edges(-3, 3))
function down(hi) {
  let c = 0
  for (let k = hi; k >= 0; k--) c += k * 0
  return c + ':' + (1 / (hi * 0))
}
for (let r = 0; r < 200; r++) down(5)
console.log(down(3), down(-1), down(2147483647 - 2147483647))
function mul0(m) {
  let s = 0
  for (let k = 0; k < m; k++) s += 1 / ((k - 1) * 0)
  return s
}
for (let r = 0; r < 200; r++) mul0(3)
console.log(mul0(1), mul0(3))
