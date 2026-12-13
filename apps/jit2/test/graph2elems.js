// --graph2 (E35): packed elements, holes, out-of-bounds reads, writes that
// grow, element kinds that change mid-loop, Math builtins.
function dot(a, b) {
  let s = 0
  for (let i = 0; i < a.length; i++) s += a[i] * b[i]
  return s
}
const x = [], y = []
for (let i = 0; i < 64; i++) { x.push(i * 0.5); y.push(i) }
let d = 0
for (let r = 0; r < 300; r++) d += dot(x, y)
console.log(d)
// holes and out-of-bounds after warm-up
const h = [1, 2, , 4]
console.log(dot(h, [1, 1, 1, 1]), dot([1, 2, 3], [1, 2]))

function fill(n, v) {
  const a = []
  for (let i = 0; i < n; i++) a[i] = v + i
  let s = 0
  for (let i = 0; i < n; i++) s += a[i]
  return s
}
let f = 0
for (let r = 0; r < 200; r++) f += fill(30, r % 2 ? 1 : 1.5)
console.log(f, fill(5, 'z'))

function scale(a, k) {
  for (let i = 0; i < a.length; i++) a[i] = a[i] * k
  return a
}
const s1 = [1, 2, 3, 4, 5, 6, 7, 8]
for (let r = 0; r < 300; r++) scale(s1, r % 2 ? 2 : 0.5)
console.log(s1.join())
const s2 = [1, 2, 3]
s2[10] = 4
console.log(scale(s2, 3).join())
console.log(scale(["a", 1, null], 2).join())

function maths(n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    s += Math.sqrt(i) + Math.abs(i - 10) + Math.floor(i / 3) + Math.ceil(i / 4)
    s += Math.min(i, 7) + Math.max(i, 3) + Math.trunc(-i / 2)
  }
  return s
}
let mm = 0
for (let r = 0; r < 200; r++) mm += maths(40)
console.log(mm)
// a builtin replaced after compile
const sq = Math.sqrt
Math.sqrt = function (v) { return v + 1 }
console.log(maths(10))
Math.sqrt = sq
console.log(maths(10))

// 2-d packed arrays (rows of arrays)
function mat(n) {
  const a = []
  for (let i = 0; i < n; i++) { const row = []; for (let j = 0; j < n; j++) row.push(i + j); a.push(row) }
  let t = 0
  for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) t += a[i][j] * a[j][i]
  return t
}
let mt = 0
for (let r = 0; r < 50; r++) mt += mat(12)
console.log(mt)
