// alike functions keep their own numbers through every tier (a MirJit
// template once shared one function's constants with the rest)
const arr = []
for (let i = 0; i < 64; i++) arr.push(i * 0.5)
function f0(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * 2; return s }
function f1(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * 3; return s }
let r0 = 0, r1 = 0
for (let r = 0; r < 200; r++) r0 = f0(arr)
for (let r = 0; r < 200; r++) r1 = f1(arr)
console.log(r0, r1)

// a deopt in the middle of a loop keeps the locals read after it and drops
// the ones written before their next read (t, u)
function mixed(a, out) {
  let s = 0, t = 0, n = 0
  for (let i = 0; i < a.length; i++) {
    t = a[i] * 2
    const u = t + 1
    s += u
    out[i & 7] = s
    n++
  }
  return s + n + t
}
const nums = []
for (let i = 0; i < 300; i++) nums.push(i)
const out = new Float64Array(8)
let m = 0
for (let r = 0; r < 300; r++) m += mixed(nums, out)
const odd = nums.slice()
odd[150] = '5'
odd[151] = {valueOf: () => 7}
console.log(m, mixed(odd, out), Array.from(out).join())

// a function that writes, without a loop, whose bails all come before its
// write: a leaf compiled callers enter, which starts over on another shape
function P(x) { this.x = x; this.y = 0 }
P.prototype.set = function (v) { this.y = v }
function both(o, v) { o.x = v; o.y = v * 1.5 }
const ps = []
for (let i = 0; i < 8; i++) ps.push(new P(i))
function drive(n) {
  let ty = 0
  for (let r = 0; r < n; r++)
    for (let i = 0; i < ps.length; i++) {
      const p = ps[i]
      p.set(r & 1 ? r + 0.25 : r)
      both(p, r)
      ty += p.y
    }
  return ty
}
const ty = drive(400)
const odd2 = {z: 1, y: 2}
P.prototype.set.call(odd2, 3.5)
const odd3 = Object.create({set y(v) { this.w = v }})
P.prototype.set.call(odd3, 4)
console.log(ty, odd2.y, odd3.w, JSON.stringify(odd3), ps[3].y)
