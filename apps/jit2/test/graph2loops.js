// --graph2 (E35): loops, nested loops, OSR entry into an inner loop, int
// overflow to double inside a loop, compares and branches of every kind.
function sum(n) {
  let s = 0
  for (let i = 0; i < n; i++) s += i
  return s
}
let t = 0
for (let r = 0; r < 200; r++) t += sum(r)
console.log(t)

// overflow: the accumulator leaves int32 after many compiles
function over(n, k) {
  let s = 0
  for (let i = 0; i < n; i++) s = s + k * i
  return s
}
let o = 0
for (let r = 0; r < 200; r++) o += over(100, r < 150 ? 3 : 100000000)
console.log(o, over(10, 2147483647), over(5, -2147483648))

// mul overflow and -0
function mul(a, b, n) {
  let p = 1
  for (let i = 0; i < n; i++) p = p * a + b
  return p
}
let m = 0
for (let r = 0; r < 200; r++) m += mul(r % 3 ? 2 : 3, r % 5, 10 + (r % 7))
console.log(m, mul(65536, 0, 3), 1 / mul(0, -0, 2), mul(-1, 0, 3))

// OSR: one call, a long-running inner loop
function osr(n) {
  let s = 0
  for (let i = 0; i < n; i++)
    for (let j = 0; j < n; j++) s = (s + i * j) % 1000003
  return s
}
console.log(osr(700))

// nested with break/continue and while/do loops
function nest(n) {
  let c = 0, i = 0
  while (i < n) {
    let j = 0
    do {
      if (j % 3 === 0) { j++; continue }
      if (j > i) break
      c += j ^ i
      j++
    } while (j < n)
    i++
  }
  return c
}
let q = 0
for (let r = 0; r < 100; r++) q += nest(20 + (r % 4))
console.log(q)

// doubles, compares, bitwise, mod, shifts, negation
function mix(n) {
  let d = 0.5, b = 0, z = 0
  for (let i = 1; i < n; i++) {
    d = d * 1.0001 + i / 7
    b = (b + (i << 3) - (i >> 1) + (i >>> 2)) | 0
    z += (i % 5) - (-i % 3) + (i & 7) - (i | 1)
    if (d > 1e6) d = d - 1e6
    if (i <= 3 || i >= n - 2) z += -i
    if (i == 10) z++
    if (i != 11) z--
  }
  return [d.toFixed(6), b, z]
}
for (let r = 0; r < 120; r++) mix(50)
console.log(mix(50).join(), mix(1).join(), mix(1000).join())

// a counter that becomes a double mid-loop and booleans
function cnt(xs) {
  let c = 0, f = false
  for (let i = 0; i < xs.length; i++) { c += xs[i]; f = !f }
  return [c, f]
}
const a1 = [], a2 = []
for (let i = 0; i < 40; i++) { a1.push(i); a2.push(i === 20 ? 0.25 : i) }
let cc = 0
for (let r = 0; r < 300; r++) cc += cnt(r < 250 ? a1 : a2)[0]
console.log(cc, cnt([]).join(), cnt([2147483647, 1]).join())
