// Bounds checks of an induction variable hoisted to the preheader (E32-A2):
// a loop reading past the end, an array shortened in the loop, a negative or
// changing start, a bound that is a length, and holes.
function sum(a, n) {
  let s = 0
  for (let k = 0; k < n; k++) s += a[k]
  return s
}
const A = []
for (let q = 0; q < 64; q++) A.push(q * 0.5)
let acc = 0
for (let r = 0; r < 400; r++) acc += sum(A, 64 - r % 3)
console.log(acc)
// past the end: undefined, NaN, on the last round
console.log(sum(A, 65), sum(A, 0), sum(A, -5))
for (let r = 0; r < 300; r++) acc += sum(A, r % 2 ? 64 : 65)
console.log(acc)

// from a start not known >= 0
function from(a, lo, hi) {
  let s = 0
  for (let k = lo; k < hi; k++) s += a[k] === undefined ? 100 : a[k]
  return s
}
for (let r = 0; r < 300; r++) from(A, r % 4, 60)
console.log(from(A, -3, 4), from(A, 60, 70), from(A, 0, 64))

// shortened inside the loop
function shrink(a, n) {
  let s = 0
  for (let k = 0; k < n; k++) {
    s += a[k]
    if (k === 10) a.length = 12
  }
  return s
}
for (let r = 0; r < 200; r++) shrink(A.slice(), 11)
console.log(shrink(A.slice(), 11), shrink(A.slice(), 20))

// the bound a length; two arrays, one shorter
function dot(a, b) {
  let s = 0
  for (let k = 0; k < a.length; k++) s += a[k] * b[k]
  return s
}
const B = A.slice(0, 40)
for (let r = 0; r < 300; r++) dot(B, A)
console.log(dot(B, A), dot(A, B), dot([], A))

// rows of a matrix, a hole in one
function mm(a, b, n) {
  let t = 0
  for (let i = 0; i < n; i++) {
    const ai = a[i]
    for (let j = 0; j < n; j++) {
      let s = 0
      for (let k = 0; k < n; k++) s += ai[k] * b[k][j]
      t += s
    }
  }
  return t
}
const M = [], N = 8
for (let i = 0; i < N; i++) { const r = []; for (let j = 0; j < N; j++) r.push(i + j * 0.25); M.push(r) }
let mt = 0
for (let r = 0; r < 60; r++) mt += mm(M, M, N)
console.log(mt)
const H = M.map(r => r.slice()); H[3] = []; H[3][7] = 1
const S = M.map(r => r.slice()); S[6] = S[6].slice(0, 4)
console.log(mm(H, M, N), mm(M, H, N), mm(S, M, N), mm(M, S, N), mm(M, M, N + 1 > N ? N : 0))

// o + i: an offset below 0, past the end, at the int32 edge
function off(a, o, n) {
  let s = 0
  for (let k = 0; k < n; k++) { const ix = o + k; s += a[ix] === undefined ? 1000 : a[ix] }
  return s
}
for (let r = 0; r < 300; r++) off(A, r % 8, 40)
console.log(off(A, -2, 5), off(A, 60, 10), off(A, 2147483640, 20), off(A, -2147483648, 3), off(A, 24, 40))
function ovf(o, n) {
  let s = 0
  for (let k = 0; k < n; k++) s += (o + k) - o * 1
  return s
}
for (let r = 0; r < 300; r++) ovf(r, 50)
console.log(ovf(2147483600, 100), ovf(-2147483648, 10), ovf(2147483647, 1), ovf(5, 0))
function row(a, i, n) {
  let s = 0
  for (let k = 0; k < n; k++) s += a[i * n + k] + a[k + 1]
  return s
}
for (let r = 0; r < 300; r++) row(A, r % 7, 8)
console.log(row(A, 7, 8), row(A, 8, 8), row(A, 0, 63), row(A, 3, 0), row(A, -1, 8))

// s * i + o: a column of a flat matrix; a negative stride, a product past
// 2^31, a column past the end
function col(a, n, j, m) {
  let s = 0
  for (let k = 0; k < m; k++) s += a[k * n + j]
  return s
}
for (let r = 0; r < 300; r++) col(A, 8, r % 8, 8)
console.log(col(A, 8, 7, 8), col(A, 8, 8, 8), col(A, -8, 63, 8), col(A, 8, 0, 9), col(A, 0, 3, 5))
function prod(n, m, o) {
  let s = 0
  for (let k = 0; k < m; k++) s += k * n + o
  return s
}
for (let r = 0; r < 300; r++) prod(r, 30, 7)
console.log(prod(100000, 30000, 0), prod(-5, 10, 0), prod(71582788, 31, 0), prod(3, 10, 2147483640), prod(7, 0, 1))
