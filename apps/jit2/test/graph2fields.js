// --graph2 (E35): own fields, layouts that change mid-loop, transitions,
// generic calls inside loops, exits at field reads and writes.
function Body(x, v) { this.x = x; this.v = v }
function step(bs, dt) {
  for (let i = 0; i < bs.length; i++) {
    const b = bs[i]
    b.x = b.x + dt * b.v
  }
  let e = 0
  for (let i = 0; i < bs.length; i++) e += bs[i].x
  return e
}
const bs = []
for (let i = 0; i < 10; i++) bs.push(new Body(i, i * 0.1))
let e = 0
for (let r = 0; r < 300; r++) e += step(bs, 0.01)
console.log(e.toFixed(6))
// another layout mid-array, then a field turning into a string
bs[5] = {v: 1, x: 2}
console.log(step(bs, 0.5).toFixed(6))
bs[3].x = 'q'
console.log(step(bs, 1))

function tally(os) {
  let s = 0
  for (let i = 0; i < os.length; i++) { const o = os[i]; s += o.n; o.seen = 1 }
  return s
}
const os = []
for (let i = 0; i < 20; i++) os.push({n: i})
let t = 0
for (let r = 0; r < 200; r++) t += tally(os)
console.log(t, os[0].seen)
const os2 = []
for (let i = 0; i < 20; i++) os2.push(i % 3 ? {n: i, seen: 0} : {k: 1, n: i})
console.log(tally(os2), tally([{n: 1}, {n: 2.5}, {n: 'x'}]))

function sq(v) { return v * v }
function calls(n) {
  let s = 0
  for (let i = 0; i < n; i++) s += sq(i) + (i & 1 ? sq(0.5) : 0)
  return s
}
let c = 0
for (let r = 0; r < 200; r++) c += calls(30)
console.log(c)

let gv = 3
function glob(n) {
  let s = 0
  for (let i = 0; i < n; i++) s += gv
  return s
}
let g = 0
for (let r = 0; r < 200; r++) { g += glob(20); if (r === 150) gv = 0.5 }
console.log(g)
function lengths(xs) {
  let s = 0
  for (let i = 0; i < 50; i++) s += xs.length
  return s
}
let l = 0
for (let r = 0; r < 200; r++) l += lengths(r < 190 ? [1, 2] : 'abc')
console.log(l)
